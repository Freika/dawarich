# frozen_string_literal: true

require 'rails_helper'
require 'tempfile'

RSpec.describe Gpx::TrackImporter do
  describe '#call' do
    subject(:parser) { described_class.new(import, user.id).call }

    let(:user) { create(:user) }
    let(:file_path) { Rails.root.join('spec/fixtures/files/gpx/gpx_track_single_segment.gpx') }
    let(:file) { Rack::Test::UploadedFile.new(file_path, 'application/xml') }
    let(:import) { create(:import, user:, name: 'gpx_track.gpx', source: 'gpx') }

    before do
      import.file.attach(file)
    end

    context 'when file has a single segment' do
      it 'creates points' do
        expect { parser }.to change { Point.count }.by(10)
      end

      it 'stores altitude_decimal when supported' do
        parser

        expect(user.points.order(:timestamp, :id).first.altitude_decimal).to eq(BigDecimal('824.93'))
      end

      it 'broadcasts importing progress' do
        expect_any_instance_of(Imports::Broadcaster).to receive(:broadcast_import_progress).exactly(1).time

        parser
      end
    end

    context 'when altitude_decimal is not supported' do
      let(:upserted_rows) { [] }

      before do
        allow(Point).to receive(:altitude_decimal_supported?).and_return(false)
        allow(Point).to receive(:upsert_all).and_wrap_original do |original, records, **options|
          upserted_rows.concat(records)
          original.call(records, **options)
        end
      end

      it 'imports points without passing altitude_decimal to upsert_all' do
        expect { parser }.to change { Point.count }.by(10)

        expect(upserted_rows).not_to be_empty
        expect(upserted_rows).to all(satisfy { |attrs| attrs.key?(:altitude) && !attrs.key?(:altitude_decimal) })
        expect(user.points.order(:timestamp).first.read_attribute(:altitude)).to be_present
      end
    end

    context 'when file has multiple segments' do
      let(:file_path) { Rails.root.join('spec/fixtures/files/gpx/gpx_track_multiple_segments.gpx') }

      it 'creates points' do
        expect { parser }.to change { Point.count }.by(43)
      end

      it 'broadcasts importing progress' do
        expect_any_instance_of(Imports::Broadcaster).to receive(:broadcast_import_progress).exactly(1).time

        parser
      end
    end

    context 'when file has multiple tracks' do
      let(:file_path) { Rails.root.join('spec/fixtures/files/gpx/gpx_track_multiple_tracks.gpx') }

      it 'creates points' do
        expect { parser }.to change { Point.count }.by(34)
      end

      it 'broadcasts importing progress' do
        expect_any_instance_of(Imports::Broadcaster).to receive(:broadcast_import_progress).exactly(1).time

        parser
      end

      it 'creates points with correct data' do
        parser

        point = user.points.first

        expect(point.lat).to eq(37.1722103)
        expect(point.lon).to eq(-3.55468)
        expect(point.altitude).to eq(1066.4)
        expect(point.timestamp).to eq(Time.zone.parse('2024-04-21T10:19:55Z').to_i)
        expect(point.velocity).to eq('2.9')
      end

      it 'does not persist raw_data for imported points' do
        parser

        expect(user.points.pluck(:raw_data).uniq).to eq([{}])
      end
    end

    context 'when a track point has an invalid timestamp' do
      let(:file_path) do
        path = Rails.root.join('tmp', "gpx_invalid_timestamp_#{SecureRandom.hex(4)}.gpx")
        File.write(path, <<~XML)
          <?xml version="1.0" encoding="UTF-8"?>
          <gpx version="1.1" creator="Synthetic Export" xmlns="http://www.topografix.com/GPX/1/1">
            <trk><trkseg>
              <trkpt lat="52.5200" lon="13.4050"><time>not-a-timestamp</time></trkpt>
              <trkpt lat="51.5072" lon="-0.1276"><time>2026-00-00T00:00:00Z</time></trkpt>
              <trkpt lat="40.7128" lon="-74.0060"><time zone="UTC">2026-08-06T15:00:00Z</time></trkpt>
              <trkpt lat="48.8566" lon="2.3522"><time>2026-08-06T15:56:21Z</time></trkpt>
            </trkseg></trk>
          </gpx>
        XML
        path
      end

      after { File.delete(file_path) if File.exist?(file_path) }

      it 'skips the invalid point and imports valid points' do
        expect { parser }.to change { Point.count }.by(1)
        expect(user.points.last.timestamp).to eq(Time.zone.parse('2026-08-06T15:56:21Z').to_i)
      end

      it 'records how many points were skipped for their time on the import' do
        parser

        expect(import.reload.raw_data['unreadable_times_skipped']).to eq(3)
      end
    end

    context 'when timestamps use a space separator or no UTC offset' do
      let(:file_path) do
        path = Rails.root.join('tmp', "gpx_loose_timestamp_#{SecureRandom.hex(4)}.gpx")
        File.write(path, <<~XML)
          <?xml version="1.0" encoding="UTF-8"?>
          <gpx version="1.1" creator="Synthetic Export" xmlns="http://www.topografix.com/GPX/1/1">
            <trk><trkseg>
              <trkpt lat="52.5200" lon="13.4050"><time>2026-08-06 15:56:21Z</time></trkpt>
              <trkpt lat="48.8566" lon="2.3522"><time>2026-08-06T19:00:00</time></trkpt>
            </trkseg></trk>
          </gpx>
        XML
        path
      end

      after { File.delete(file_path) if File.exist?(file_path) }

      it 'imports them, reading offset-less times in the app time zone' do
        Time.use_zone('Europe/Berlin') { parser }

        expect(user.points.order(:timestamp).pluck(:timestamp)).to eq(
          [Time.utc(2026, 8, 6, 15, 56, 21).to_i, Time.utc(2026, 8, 6, 17, 0, 0).to_i]
        )
      end
    end

    context 'when file exported from Garmin' do
      let(:file_path) { Rails.root.join('spec/fixtures/files/gpx/garmin_example.gpx') }

      it 'creates points with correct data' do
        parser

        point = user.points.first

        expect(point.lat).to eq(10.758321212464024)
        expect(point.lon).to eq(106.64234449272531)
        expect(point.altitude).to eq(17.63)
        expect(point.timestamp).to eq(1_730_626_211)
        expect(point.velocity).to eq('2.8')
      end
    end

    context 'when file exported from Arc' do
      context 'when file has empty tracks' do
        let(:file_path) { Rails.root.join('spec/fixtures/files/gpx/arc_example.gpx') }

        it 'creates points' do
          expect { parser }.to change { Point.count }.by(6)
        end
      end
    end

    context 'when a UTF-8 BOM overrides an incorrect UTF-16 declaration' do
      let(:file_path) do
        path = Rails.root.join('tmp', "gpx_mismatched_encoding_#{SecureRandom.hex(4)}.gpx")
        content = <<~XML
          <?xml version="1.0" encoding="utf-16"?>
          <gpx version="1.1" creator="Anonymized Export" xmlns="http://www.topografix.com/GPX/1/1">
            <trk><trkseg>
              <trkpt lat="52.5200" lon="13.4050">
                <ele>34.0</ele><time>2024-06-15T10:30:00Z</time>
              </trkpt>
            </trkseg></trk>
          </gpx>
        XML
        File.binwrite(path, "\xEF\xBB\xBF".b + content)
        path
      end

      after { File.delete(file_path) if File.exist?(file_path) }

      it 'uses the BOM to import the track point' do
        expect { parser }.to change { Point.count }.by(1)
      end
    end

    context 'when a UTF-16BE BOM identifies genuinely multi-byte content' do
      let(:file_path) do
        path = Rails.root.join('tmp', "gpx_utf16be_#{SecureRandom.hex(4)}.gpx")
        content = <<~XML
          <?xml version="1.0" encoding="utf-16"?>
          <gpx version="1.1" creator="Anonymized Export" xmlns="http://www.topografix.com/GPX/1/1">
            <trk><trkseg>
              <trkpt lat="52.5200" lon="13.4050">
                <ele>34.0</ele><time>2024-06-15T10:30:00Z</time>
              </trkpt>
            </trkseg></trk>
          </gpx>
        XML
        File.binwrite(path, "\xFE\xFF".b + content.encode('UTF-16BE').b)
        path
      end

      after { File.delete(file_path) if File.exist?(file_path) }

      it 'decodes the UTF-16 track via the preserved BOM' do
        expect { parser }.to change { Point.count }.by(1)
      end
    end

    context 'when trackpoints have blank or missing elevation' do
      let(:file_path) { gpx_path }
      let(:gpx_path) do
        file = Tempfile.new(['gpx_blank_elevation', '.gpx'])
        file.write(gpx_content)
        file.close
        file.path
      end
      let(:gpx_content) do
        <<~GPX
          <?xml version="1.0" encoding="UTF-8"?>
          <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1">
            <trk>
              <trkseg>
                <trkpt lat="51.0" lon="7.0">
                  <ele></ele>
                  <time>2026-01-01T00:00:00Z</time>
                </trkpt>
                <trkpt lat="51.1" lon="7.1">
                  <time>2026-01-01T00:01:00Z</time>
                </trkpt>
              </trkseg>
            </trk>
          </gpx>
        GPX
      end

      after { FileUtils.rm_f(gpx_path) }

      it 'imports points with zero elevation' do
        expect { parser }.to change { Point.count }.by(2)

        expect(user.points.order(:timestamp).pluck(:altitude_decimal)).to eq([BigDecimal('0.0'), BigDecimal('0.0')])
      end
    end

    context 'when speed and course are direct children of the track point' do
      let(:file_path) { gpx_path }
      let(:gpx_path) do
        file = Tempfile.new(['gpx_direct_speed', '.gpx'])
        file.write(gpx_content)
        file.close
        file.path
      end
      let(:gpx_content) do
        <<~GPX
          <?xml version="1.0" encoding="UTF-8"?>
          <gpx version="1.0" xmlns="http://www.topografix.com/GPX/1/0">
            <trk>
              <trkseg>
                <trkpt lat="51.0" lon="7.0">
                  <time>2026-01-01T00:00:00Z</time>
                  <course>181.5</course>
                  <speed>4.25</speed>
                </trkpt>
                <trkpt lat="51.1" lon="7.1">
                  <time>2026-01-01T00:01:00Z</time>
                  <course>4000</course>
                  <speed></speed>
                </trkpt>
              </trkseg>
            </trk>
          </gpx>
        GPX
      end

      after { FileUtils.rm_f(gpx_path) }

      it 'imports them and leaves unusable values empty' do
        parser

        expect(user.points.order(:timestamp).pluck(:velocity, :course)).to eq([['4.3', 181.5], [nil, nil]])
      end
    end

    context 'when the file was exported from Dawarich' do
      let(:exporter) { create(:user) }
      let(:gpx_file) do
        create(:point, :with_known_location, user: exporter, velocity: '10.5', course: 180.0)
        Exports::PointGpxSerializer.new(exporter.points, 'export').call
      end
      let(:file_path) { gpx_file.path }

      after { gpx_file.close! }

      it 'keeps speed and course' do
        parser

        expect(user.points.pluck(:velocity, :course)).to eq([['10.5', 180.0]])
      end
    end
  end
end
