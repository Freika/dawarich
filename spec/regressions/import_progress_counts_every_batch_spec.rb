# frozen_string_literal: true

require 'rails_helper'

# Imports report progress per batch, and the reported value must be the
# running total, not one batch's size. Imports::Create writes the exact count
# once an import finishes, so this checks the importers directly.
RSpec.describe 'Import progress while several batches run' do
  let(:user) { create(:user) }

  before do
    # Report after every point so each batch reaches the import record.
    stub_const('Imports::Broadcaster::BROADCAST_POINT_INTERVAL', 1)
  end

  it 'counts every TCX batch' do
    stub_const('Tcx::Importer::BATCH_SIZE', 1)
    import = create(:import, user:, source: :tcx)
    trackpoints = (0..2).map do |minute|
      <<~XML
        <Trackpoint>
          <Time>2024-01-01T10:0#{minute}:00.000Z</Time>
          <Position><LatitudeDegrees>-40.0#{minute}</LatitudeDegrees><LongitudeDegrees>-140.0</LongitudeDegrees></Position>
        </Trackpoint>
      XML
    end.join

    Tempfile.create(['three_points', '.tcx']) do |file|
      file.write(<<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities><Activity Sport="Running"><Lap StartTime="2024-01-01T10:00:00.000Z">
            <Track>#{trackpoints}</Track>
          </Lap></Activity></Activities>
        </TrainingCenterDatabase>
      XML
      file.flush

      Tcx::Importer.new(import, user.id, file.path).call
    end

    expect(import.points.count).to eq(3)
    expect(import.reload.processed).to eq(3)
  end

  it 'counts every OwnTracks batch' do
    stub_const('OwnTracks::Importer::BATCH_SIZE', 1)
    import = create(:import, user:, name: '2024-03.rec')
    import.file.attach(io: File.open(Rails.root.join('spec/fixtures/files/owntracks/2024-03.rec')),
                       filename: '2024-03.rec', content_type: 'text/plain')

    OwnTracks::Importer.new(import, user.id).call

    expect(import.points.count).to be > 1
    expect(import.reload.processed).to eq(import.points.count)
  end

  it 'counts every GPX batch' do
    stub_const('Gpx::TrackImporter::BATCH_SIZE', 1)
    import = create(:import, user:, source: :gpx)

    Gpx::TrackImporter.new(import, user.id, fixture_path('gpx/gpx_track_single_segment.gpx')).call

    expect(import.points.count).to eq(10)
    expect(import.reload.processed).to eq(10)
  end

  it 'counts every KML batch across placemarks and gx:Tracks' do
    stub_const('Kml::Importer::BATCH_SIZE', 1)
    import = create(:import, user:, name: 'mixed.kml', source: :kml)

    Tempfile.create(['mixed', '.kml']) do |file|
      file.write(<<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2">
          <Document>
            <Placemark><TimeStamp><when>2024-01-15T12:00:00Z</when></TimeStamp>
              <Point><coordinates>-122.0841,37.4220,10</coordinates></Point></Placemark>
            <Placemark><TimeStamp><when>2024-01-15T13:00:00Z</when></TimeStamp>
              <Point><coordinates>-122.0851,37.4230,15</coordinates></Point></Placemark>
            <Placemark><gx:Track>
              <when>2024-01-20T08:00:00Z</when><when>2024-01-20T08:01:00Z</when>
              <gx:coord>-122.0941 37.4320 10</gx:coord><gx:coord>-122.0951 37.4330 12</gx:coord>
            </gx:Track></Placemark>
          </Document>
        </kml>
      XML
      file.flush

      Kml::Importer.new(import, user.id, file.path).call
    end

    expect(import.points.count).to eq(4)
    expect(import.reload.processed).to eq(4)
  end

  it 'counts every CSV batch, including the last partial one' do
    stub_const('Csv::Importer::BATCH_SIZE', 2)
    import = create(:import, user:, source: :csv)

    Csv::Importer.new(import, user.id, fixture_path('csv/gpslogger.csv')).call

    expect(import.points.count).to eq(3)
    expect(import.reload.processed).to eq(3)
  end

  def fixture_path(name)
    Rails.root.join('spec/fixtures/files', name).to_s
  end
end
