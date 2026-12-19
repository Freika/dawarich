# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Google Semantic Location History imports give stops useful place names' do
  let(:user) { create(:user) }
  let(:import) { create(:import, user:, source: :google_semantic_history, skip_background_processing: true) }
  # Made-up coordinates in the open South Pacific, with no real location data.
  let(:location) do
    { latitudeE7: -481_234_500, longitudeE7: -1_335_432_100, placeId: 'synthetic-stop' }
  end

  before { configure_instance_geocoding }

  def extract(attributes, duration: { startTimestamp: '2021-04-01T10:00:00Z', endTimestamp: '2021-04-01T11:00:00Z' })
    json = { timelineObjects: [{ placeVisit: {
      location: location.merge(attributes), duration:
    } }] }.to_json
    import.file.attach(io: StringIO.new(json), filename: '2021_APRIL.json', content_type: 'application/json')
    EnhancedImport::ExtractJob.new.perform(import.id)
  end

  it 'leaves a stop with only a category unnamed and looks its name up' do
    expect { extract({ semanticType: 'TYPE_SEARCHED_ADDRESS' }) }.to have_enqueued_job(ReverseGeocodingJob).once

    expect(user.places.sole.name).to eq(Place::DEFAULT_NAME)
  end

  it 'keeps the name Google provides' do
    expect { extract({ name: 'Synthetic Cafe', semanticType: 'TYPE_SEARCHED_ADDRESS' }) }
      .not_to have_enqueued_job(ReverseGeocodingJob)

    expect(user.visits.sole.display_name).to eq('Synthetic Cafe')
  end

  it 'recognises an imported visit by its millisecond times when its stop now goes to another place' do
    duration = { startTimestampMs: '1617271200123', endTimestampMs: '1617274800457' }
    extract({ semanticType: 'TYPE_HOME' }, duration:)
    create(:home, user:, place: create(:place, user:, name: 'Our flat', latitude: -48.1235, longitude: -133.54321))

    expect { extract({ semanticType: 'TYPE_HOME' }, duration:) }.not_to change(user.visits, :count)
  end

  it "puts a home stop on the user's Home" do
    home = create(:home, user:, place: create(:place, user:, name: 'Our flat',
                                                      latitude: -48.12345, longitude: -133.54321))

    extract({ semanticType: 'TYPE_HOME' })

    expect(user.visits.sole).to have_attributes(place: home.place, display_name: 'Our flat')
  end
end
