# frozen_string_literal: true

require 'rails_helper'

# Production trip `Visits::Suggest -> ReverseGeocodingJob('place', id) ->
# ReverseGeocoding::Places::FetchData`: the lookup for the visit's place used to
# bulk-insert every other nearby feature the provider returned as a Place with
# no visit, so each fresh stay added the neighbouring houses, the street and the
# postcode to the Places list. One stay must leave exactly one place.
RSpec.describe 'Visit suggestion reverse geocoding saves no nearby features as places' do
  include ActiveJob::TestHelper

  let!(:user) { create(:user) }
  let(:start_at) { Time.zone.local(2020, 1, 1, 0, 0, 0) }
  let(:end_at) { Time.zone.local(2020, 1, 1, 5, 0, 0) }

  def feature(osm_id, osm_key, name, coordinates)
    double(data: {
             'geometry' => { 'coordinates' => coordinates },
             'properties' => {
               'osm_id' => osm_id,
               'osm_key' => osm_key,
               'osm_value' => 'house',
               'name' => name,
               'city' => 'Moscow',
               'country' => 'Russia'
             }
           })
  end

  # A provider that ignores `limit` answers with the venue at the stay plus the
  # neighbouring features, as the old `limit: 10` lookup asked for.
  let(:nearby_results) do
    [feature(1000, 'amenity', 'Cafe Riquet', [37.6173, 55.755826])] +
      (1..9).map { |i| feature(1000 + i, 'building', "Neighbour #{i}", [37.6173 + (i * 0.0002), 55.755826]) }
  end

  before do
    configure_instance_geocoding
    allow(Geocoder).to receive(:search).and_return(nearby_results)
    12.times { |i| create(:point, :with_known_location, user:, timestamp: start_at + (i * 5).minutes) }
    clear_enqueued_jobs
  end

  it 'leaves only the visited place after its reverse geocoding job runs' do
    Visits::Suggest.new(user, start_at:, end_at:).call

    expect(user.places.count).to eq(1)
    place = user.places.first
    expect(user.visits.pluck(:place_id)).to eq([place.id])

    perform_enqueued_jobs(only: ReverseGeocodingJob)

    expect(user.places.count).to eq(1)
    expect(place.reload.reverse_geocoded_at).to be_present
    expect(place.name).to eq('Cafe Riquet (House)')
  end
end
