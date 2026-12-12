# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OwnTracks::Importer do
  describe '#call' do
    subject(:parser) { described_class.new(import, user.id).call }

    let(:user) { create(:user) }
    let(:import) { create(:import, user:, name: '2024-03.rec') }
    let(:file_path) { Rails.root.join('spec/fixtures/files/owntracks/2024-03.rec') }
    let(:file) { Rack::Test::UploadedFile.new(file_path, 'text/plain') }

    before do
      import.file.attach(io: File.open(file_path), filename: '2024-03.rec', content_type: 'text/plain')
    end

    context 'when file exists' do
      it 'creates points' do
        expect { parser }.to change { Point.count }.by(9)
      end

      it 'correctly writes attributes' do
        parser

        point = user.points.first
        expect(point.lonlat.x).to be_within(0.001).of(13.332)
        expect(point.lonlat.y).to be_within(0.001).of(52.225)
        expect(point.attributes.except('lonlat')).to include(
          'battery_status' => 'charging',
          'battery' => 94,
          'ping' => '100.266',
          'altitude' => 36,
          'accuracy' => 10,
          'vertical_accuracy' => 4,
          'velocity' => '1.4',
          'connection' => 'wifi',
          'ssid' => 'Home Wifi',
          'bssid' => 'b0:f2:8:45:94:33',
          'trigger' => 'background_event',
          'tracker_id' => 'RO',
          'timestamp' => 1_709_283_789,
          'inrids' => ['5f1d1b'],
          'in_regions' => ['home'],
          'topic' => 'owntracks/test/iPhone 12 Pro',
          'visit_id' => nil,
          'user_id' => user.id,
          'country' => nil,
          'motion_data' => { 'm' => 1, '_type' => 'location' }
        )
      end

      it 'does not persist raw_data for imported points' do
        parser

        expect(Point.where(import_id: import.id).pluck(:raw_data).uniq).to eq([{}])
      end

      it 'correctly converts speed' do
        parser

        expect(user.points.first.velocity).to eq('1.4')
      end

      it 'updates the import processed counter' do
        parser

        expect(import.reload.processed).to eq(9)
      end
    end

    context 'when the file spans more than one insert batch' do
      before do
        stub_const('OwnTracks::Importer::BATCH_SIZE', 2)
      end

      it 'inserts every point across batches' do
        expect { parser }.to change { Point.count }.by(9)
      end

      it 'reports progress as each batch is inserted' do
        updates = []
        allow_any_instance_of(described_class)
          .to receive(:broadcast_import_progress) { |_, _, count| updates << count }

        parser

        # 9 points in batches of 2 -> 4 full batches (1..4) then the remainder.
        expect(updates).to eq([2, 2, 2, 2, 1])
      end
    end

    context 'with a file path that can be streamed' do
      subject(:parser) { described_class.new(import, user.id, file_path.to_s).call }

      it 'reads the file without loading it whole' do
        allow(File).to receive(:read).and_call_original

        parser

        expect(File).not_to have_received(:read).with(file_path.to_s)
      end

      it 'creates the same points as the uploaded-file path' do
        expect { parser }.to change { Point.count }.by(9)
      end
    end

    context 'when the parser streams an IO instead of a String' do
      it 'yields the same records as the whole-string path' do
        path = Rails.root.join('spec/fixtures/files/owntracks/2024-03.rec')
        from_string = OwnTracks::RecParser.new(File.read(path)).call
        from_io = File.open(path, 'rb') { |io| OwnTracks::RecParser.new(io).each.to_a }

        expect(from_io).to eq(from_string)
      end

      it 'does not yield nil for non-location records' do
        path = Rails.root.join('spec/fixtures/files/owntracks/2024-03.rec')

        records = File.open(path, 'rb') { |io| OwnTracks::RecParser.new(io).each.to_a }

        expect(records).to all(be_a(Hash))
      end
    end

    context 'when file is old' do
      let(:file_path) { Rails.root.join('spec/fixtures/files/owntracks/2023-02_old.rec') }

      it 'creates points' do
        expect { parser }.to change { Point.count }.by(9)
      end
    end
  end
end
