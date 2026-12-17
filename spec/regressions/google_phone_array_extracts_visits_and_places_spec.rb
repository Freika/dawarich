# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Google phone array export extracts visits and places' do
  it 'skips empty and reversed intervals without saving their places or losing later stops' do
    import = create(:import, source: :google_phone_takeout)
    data = %w[01 00 02].map do |hour|
      {
        startTime: '2024-01-15T01:00:00Z', endTime: "2024-01-15T#{hour}:00:00Z",
        visit: { topCandidate: { placeID: "place-#{hour}", placeLocation: "geo:12.5,#{hour}.5" } }
      }
    end
    import.file.attach(io: StringIO.new(data.to_json), filename: 'Timeline.json', content_type: 'application/json')
    import.update!(additional_data_extraction: { 'options' => { 'trust_source' => true } })

    EnhancedImport::ExtractJob.perform_now(import.id)

    expect(import.reload.extraction_counts).to include(visits: 1, places: 1)
    expect(import.user.places.sole).to eq(import.user.visits.sole.place)
  end

  it 'extracts a stop from a geo string without a place ID, including on re-extraction' do
    user = create(:user)
    import = create(:import, user:, source: :google_phone_takeout)
    data = [{
      startTime: '2024-01-15T00:00:00Z',
      endTime: '2024-01-15T01:00:00Z',
      visit: { topCandidate: { placeLocation: 'geo:-45.1234,-130.5678', probability: '0.95' } }
    }]
    import.file.attach(io: StringIO.new(data.to_json), filename: 'Timeline.json', content_type: 'application/json')

    Imports::Create.new(user, import).call
    expect(import.reload).to be_completed
    expect(import.points.count).to eq(1)

    2.times do
      import.update!(additional_data_extraction: { 'options' => { 'trust_source' => true } })
      EnhancedImport::ExtractJob.perform_now(import.id)

      expect(import.reload).to be_additional_data_extraction_completed
      expect(import.extraction_counts).to include(visits: 1, places: 1)
      expect(user.visits.count).to eq(1)
      expect(user.places.count).to eq(1)
      place = user.places.sole
      expect(place.latitude.to_f).to be_within(0.000001).of(-45.1234)
      expect(place.longitude.to_f).to be_within(0.000001).of(-130.5678)
      expect(user.visits.sole).to have_attributes(
        place_id: place.id, import_id: import.id,
        started_at: Time.zone.parse(data.first[:startTime]),
        ended_at: Time.zone.parse(data.first[:endTime]), duration: 60
      )
    end
  end
end
