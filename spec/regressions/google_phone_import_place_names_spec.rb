# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Google phone imports give stops useful place names' do
  let(:user) { create(:user) }
  let(:import) do
    create(:import, user: user, source: :google_phone_takeout,
                    name: 'synthetic-timeline.json', skip_background_processing: true)
  end
  # Made-up coordinates in the open South Pacific, with no real location data.
  let(:latitude) { -48.12345 }
  let(:longitude) { -133.54321 }
  let(:semantic_type) { 'UNKNOWN' }
  let(:geocoder_results) { [] }
  let(:payload) do
    {
      semanticSegments: [{
        startTime: '2025-04-01T10:00:00Z',
        endTime: '2025-04-01T11:00:00Z',
        visit: {
          topCandidate: {
            placeId: 'synthetic-stop',
            semanticType: semantic_type,
            probability: 0.95,
            placeLocation: { latLng: "#{latitude}°, #{longitude}°" }
          }
        }
      }]
    }
  end

  before do
    configure_instance_geocoding(photon_api_host: '127.0.0.1')
    allow(Geocoder).to receive(:search).and_return(geocoder_results)
    import.file.attach(io: StringIO.new(payload.to_json), filename: 'Timeline.json',
                       content_type: 'application/json')
    clear_enqueued_jobs
  end

  def extract_and_geocode
    EnhancedImport::ExtractJob.new.perform(import.id)
    perform_enqueued_jobs(only: ReverseGeocodingJob)
    expect(import.reload.additional_data_extraction_status).to eq('completed')
    expect(user.places.count).to eq(1)
  end

  context 'when the geocoder knows the stop' do
    let(:geocoder_results) do
      [double(data: {
                'geometry' => { 'coordinates' => [longitude, latitude] },
        'properties' => { 'osm_id' => 987_654_321, 'name' => 'Synthetic Hardware Shop' }
              })]
    end

    it 'names the visited place and the visit after the geocoder result' do
      extract_and_geocode

      expect(user.visits.count).to eq(1)
      visit = user.visits.sole
      aggregate_failures do
        expect(visit.place.name).to eq('Synthetic Hardware Shop')
        expect(visit.display_name).to eq('Synthetic Hardware Shop')
        expect(visit.place.reverse_geocoded_at).to be_present
      end
    end
  end

  %w[UNKNOWN SEARCHED_ADDRESS].each do |category|
    context "when #{category} has no geocoder result" do
      let(:semantic_type) { category }

      it 'leaves the stop unnamed rather than using its Google category as a title' do
        extract_and_geocode

        aggregate_failures do
          expect(user.places.sole.name).to eq(Place::DEFAULT_NAME)
          expect(user.visits.sole.display_name).to eq(Place::DEFAULT_NAME)
        end
      end
    end
  end

  context 'when an unlabelled frequent place has no geocoder result' do
    let(:payload) do
      {
        semanticSegments: [],
        userLocationProfile: {
          frequentPlaces: [{
            placeId: 'synthetic-frequent-stop',
            placeLocation: "#{latitude}°, #{longitude}°"
          }]
        }
      }
    end

    it 'leaves the place unnamed rather than calling it Frequent place' do
      extract_and_geocode

      expect(user.places.sole.name).to eq(Place::DEFAULT_NAME)
    end
  end

  describe 'stops around places the user already has' do
    let(:meters_north) { ->(meters) { latitude + (meters / 111_320.0) } }
    let(:geocoder_results) { [geocoded('Synthetic Street Corner')] }

    def geocoded(name, lon: longitude, lat: latitude)
      double(data: { 'geometry' => { 'coordinates' => [lon, lat] }, 'properties' => { 'name' => name } })
    end

    def segment(id:, type: 'UNKNOWN', lat: latitude, hour: 10)
      {
        startTime: format('2025-04-01T%02d:00:00Z', hour),
        endTime: format('2025-04-01T%02d:45:00Z', hour),
        visit: { topCandidate: { placeId: id, semanticType: type, probability: 0.9,
                                 placeLocation: { latLng: "#{lat}°, #{longitude}°" } } }
      }
    end

    def existing_place(name:, meters: 0, **attributes)
      lat = meters_north.call(meters)
      create(:place, user:, name:, latitude: lat, longitude:, lonlat: "POINT(#{longitude} #{lat})",
                     geodata: {}, **attributes)
    end

    def extract(segments, profile: [], source_import: import)
      json = { semanticSegments: segments, userLocationProfile: { frequentPlaces: profile } }.to_json
      source_import.file.attach(io: StringIO.new(json), filename: 'Timeline.json', content_type: 'application/json')
      EnhancedImport::ExtractJob.new.perform(source_import.id)
      expect(source_import.reload.additional_data_extraction_status).to eq('completed')
    end

    def geocode
      perform_enqueued_jobs(only: ReverseGeocodingJob)
    end

    it 'puts an unnamed stop on the named place around it' do
      shop = existing_place(name: 'Hardware Shop', meters: 20)

      extract([segment(id: 'a')])
      geocode

      expect(user.places.sole).to eq(shop)
      expect(shop.reload.name).to eq('Hardware Shop')
      expect(user.visits.sole).to have_attributes(place: shop, name: nil)
    end

    it 'does not queue a lookup for a stop that landed on a named place' do
      existing_place(name: 'Hardware Shop', meters: 20)

      expect { extract([segment(id: 'a')]) }.not_to have_enqueued_job(ReverseGeocodingJob)
    end

    it 'keeps unnamed stops Google tells apart as separate places' do
      extract([segment(id: 'a'), segment(id: 'b', lat: meters_north.call(20), hour: 12),
               segment(id: 'c', lat: meters_north.call(5_000), hour: 14)])

      expect(user.places.count).to eq(3)
      expect(user.visits.distinct.count(:place_id)).to eq(3)
    end

    it 'does not gather distant stops on one place when Google gives no place id' do
      extract([segment(id: nil), segment(id: '', lat: meters_north.call(10), hour: 12),
               segment(id: nil, lat: meters_north.call(5_000), hour: 14)])

      expect(user.places.count).to eq(2)
    end

    it 'does not pull a stop onto a place that only reaches it with a huge radius' do
      existing_place(name: 'Whole District', meters: 900, visit_radius: 5_000)

      extract([segment(id: 'a')])

      expect(user.visits.sole.place.name).to eq(Place::DEFAULT_NAME)
    end

    it 'leaves archived places alone' do
      existing_place(name: 'Closed Shop', archived_at: Time.current)

      extract([segment(id: 'a')])

      expect(user.visits.sole.place.name).to eq(Place::DEFAULT_NAME)
    end

    it 'creates nothing new when the file is extracted again after geocoding' do
      segments = [segment(id: 'a'), segment(id: 'b', lat: meters_north.call(20), hour: 12),
                  segment(id: nil, lat: meters_north.call(3_000), hour: 14),
                  segment(id: 'h', type: 'INFERRED_HOME', lat: meters_north.call(6_000), hour: 16)]
      allow(Geocoder).to receive(:search)
        .and_return([geocoded('Synthetic Corner', lon: longitude + 0.001, lat: latitude + 0.001)])
      extract(segments)
      geocode

      second = create(:import, user:, source: :google_phone_takeout, name: 'again.json',
                               skip_background_processing: true)
      expect { extract(segments, source_import: second) }
        .not_to(change { [user.places.order(:id).pluck(:id, :name), user.visits.order(:id).pluck(:id, :place_id)] })
    end

    it 'never overwrites a name the user gave before the lookup ran' do
      extract([segment(id: 'a')])
      user.places.sole.update!(name: 'My Shed')

      geocode

      expect(user.places.sole.name).to eq('My Shed')
      expect(user.visits.sole.display_name).to eq('My Shed')
    end

    it 'gives the copied label of a visit the geocoded name too' do
      extract([segment(id: 'a')])
      geocode

      expect(user.visits.sole).to have_attributes(name: nil, location_label: 'Synthetic Street Corner')
    end

    it 'leaves the stops unnamed and queues nothing without a geocoder' do
      InstanceSetting.delete_all
      InstanceSettings::Resolver.reset!

      expect { extract([segment(id: 'a')]) }.not_to have_enqueued_job(ReverseGeocodingJob)
      expect(user.places.sole.name).to eq(Place::DEFAULT_NAME)
    end

    it 'queues each unnamed place once, however many visits it has' do
      expect { extract(Array.new(5) { |i| segment(id: 'a', hour: 8 + i) }) }
        .to have_enqueued_job(ReverseGeocodingJob).once
    end

    %w[HOME INFERRED_HOME TYPE_HOME].each do |type|
      it "puts a #{type} stop on the user's Home, whatever it is called" do
        flat = existing_place(name: 'Our flat', meters: 60)
        home = create(:home, user:, place: flat)

        expect { extract([segment(id: 'h', type:)]) }.not_to(change { Home.pluck(:id, :place_id) })

        expect(user.visits.sole).to have_attributes(place: home.place, display_name: 'Our flat')
        expect(user.places.count).to eq(1)
      end
    end

    it 'puts a home stop on a place called Home in another language' do
      zuhause = existing_place(name: 'Zuhause', meters: 30)

      extract([segment(id: 'h', type: 'INFERRED_HOME')])

      expect(user.visits.sole.place).to eq(zuhause)
    end

    it "puts a work stop on the place carrying the user's Work tag" do
      office = existing_place(name: 'Synthetic Ltd', meters: 60)
      office.tags << create(:tag, user:, name: 'Work')

      extract([segment(id: 'w', type: 'INFERRED_WORK')])

      expect(user.visits.sole).to have_attributes(place: office, display_name: 'Synthetic Ltd')
    end

    it 'keeps a readable name and no Home record for a home stop far from any Home' do
      create(:home, user:, place: existing_place(name: 'Our flat', meters: 2_000))

      expect do
        extract([segment(id: 'h', type: 'INFERRED_HOME'),
                 segment(id: 'w', type: 'WORK', lat: meters_north.call(500), hour: 12)])
      end.not_to have_enqueued_job(ReverseGeocodingJob)

      expect(Home.count).to eq(1)
      expect(user.visits.order(:started_at).map(&:display_name)).to eq(%w[Home Work])
    end

    it "names unmatched home and work stops in the user's language" do
      user.update!(settings: user.settings.merge('locale' => 'de'))

      extract([segment(id: 'h', type: 'INFERRED_HOME')])

      expect(user.places.sole.name).to eq('Zuhause')
    end

    it "puts both stops on the user's own named place, whichever comes first" do
      shop = existing_place(name: 'Hardware Shop')

      extract([segment(id: 'a'), segment(id: 'b', lat: meters_north.call(20), hour: 12)])

      expect(user.places.sole).to eq(shop)
      expect(shop.visits.count).to eq(2)
    end

    it 'makes no second Home out of a stop Google first had no category for' do
      flat = existing_place(name: 'Our flat', meters: 60)
      create(:home, user:, place: flat)

      extract([segment(id: 'h'), segment(id: 'h', type: 'INFERRED_HOME', hour: 12)])

      expect(user.places.where(name: 'Home')).to be_empty
      expect(user.visits.order(:started_at).last.place).to eq(flat)
    end

    it 'does not import a visit twice when its stop would now go to another place' do
      segments = [segment(id: 'h', type: 'INFERRED_HOME'), segment(id: 'a', lat: meters_north.call(3_000), hour: 12)]
      extract(segments)
      create(:home, user:, place: existing_place(name: 'Our flat', meters: 30))
      user.visits.last.update!(place: existing_place(name: 'Picked by hand', meters: 3_500))

      expect { extract(segments) }.not_to(change { user.visits.order(:id).pluck(:id, :place_id) })
    end

    it 'leaves no empty place behind when the visit of a stop sits elsewhere by now' do
      segments = [segment(id: 'a')]
      extract(segments)
      user.visits.sole.update!(place: existing_place(name: 'Picked by hand', meters: 500))
      user.places.where(name: Place::DEFAULT_NAME).destroy_all

      expect { extract(segments) }.not_to have_enqueued_job(ReverseGeocodingJob)
      expect(user.places.sole.name).to eq('Picked by hand')
      expect(import.reload.extraction_counts).to include(visits: 1)
    end

    it 'gives a visit whose place was deleted a place and a name on the next extraction' do
      extract([segment(id: 'a')])
      visit = user.visits.sole
      Places::Destroy.new(user:, place: visit.place).call

      extract([segment(id: 'a')])
      geocode

      expect(user.visits.sole).to eq(visit)
      expect(visit.reload).to have_attributes(place: user.places.sole, display_name: 'Synthetic Street Corner',
                                              location_label: 'Synthetic Street Corner')
    end

    it 'does not bring a deleted visit back' do
      extract([segment(id: 'a')])
      user.visits.sole.soft_delete!
      user.places.sole.destroy!

      extract([segment(id: 'a')])

      expect(user.visits.active).to be_empty
      expect(user.places).to be_empty
    end

    it 'keeps two stops of the same time at different places, also when extracted again' do
      segments = [segment(id: 'mall'), segment(id: 'shop', lat: meters_north.call(80))]
      extract(segments)

      expect(user.visits.count).to eq(2)
      expect { extract(segments) }.not_to change(user.visits, :count)
    end

    it 'looks a stop up again on the next extraction when the first lookup failed' do
      allow(Geocoder).to receive(:search).and_raise(Timeout::Error)
      extract([segment(id: 'a')])
      geocode
      expect(user.places.sole.name).to eq(Place::DEFAULT_NAME)

      expect { extract([segment(id: 'a')]) }.to have_enqueued_job(ReverseGeocodingJob).once
    end

    it 'reads the HOME label of a frequent place as a category' do
      flat = existing_place(name: 'Our flat', meters: 10)
      create(:home, user:, place: flat)

      extract([], profile: [{ placeId: 'h', placeLocation: "#{latitude}°, #{longitude}°", label: 'HOME' }])

      expect(user.places.sole).to eq(flat)
    end

    it 'keeps a label Google does provide, also for a stop that came without a name' do
      extract([segment(id: 'a')],
              profile: [{ placeId: 'a', placeLocation: "#{latitude}°, #{longitude}°", label: "Synthetic Aunt's" }])

      expect(user.places.sole.name).to eq("Synthetic Aunt's")
      expect(user.visits.sole.display_name).to eq("Synthetic Aunt's")
    end
  end
end
