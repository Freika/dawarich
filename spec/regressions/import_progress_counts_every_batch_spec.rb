# frozen_string_literal: true

require 'rails_helper'

# Imports report progress per batch. TCX and OwnTracks reported each batch's
# size instead of the running total, so a long import showed 1,000 points
# while it ran (#4086; FIT was fixed in 4b33e1ee7). Imports::Create writes the
# exact count once an import finishes, so this checks the importers directly.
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
end
