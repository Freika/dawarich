# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/trips', type: :request do
  def capture_sql(&block)
    queries = []
    callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] }
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &block)
    queries
  end

  let(:valid_attributes) do
    {
      name: 'Summer Vacation 2024',
      started_at: Date.tomorrow,
      ended_at: Date.tomorrow + 7.days,
      notes: 'A wonderful week-long trip'
    }
  end

  let(:invalid_attributes) do
    {
      name: '', # name can't be blank
      start_date: nil, # dates are required
      end_date: Date.yesterday # end date can't be before start date
    }
  end
  let(:user) { create(:user) }

  before do
    allow_any_instance_of(Trip).to receive(:photos_by_day).and_return({})

    sign_in user
  end

  it 'pages the owner calendar without changing the trip list page' do
    trip = create(:trip, user:, started_at: Time.utc(2025, 1, 1, 12), ended_at: Time.utc(2025, 4, 2, 12))
    get trip_path(trip, page: 4, days_page: 2)
    html = Nokogiri::HTML(response.body)
    expect(html.css('details[data-day-key]').map { |row| row['data-day-key'] }).to eq(%w[2025-04-01 2025-04-02])
    expect(html.at_css('a[rel="prev"]')['href']).to include('page=4')
  end

  it 'links a trip to the full map with its exact date range' do
    trip = create(:trip, user: user, started_at: Time.utc(2024, 11, 27, 17, 16, 21),
                                     ended_at: Time.utc(2024, 11, 29, 9, 45, 12))
    get trip_path(trip)

    link = Nokogiri::HTML(response.body).at_css('a[data-testid="trip-open-map"]')
    expect(link).to be_present
    query = Rack::Utils.parse_query(URI.parse(link['href']).query)
    expect(Time.iso8601(query['start_at'])).to eq(trip.started_at)
    expect(Time.iso8601(query['end_at'])).to eq(trip.ended_at)
  end

  describe 'GET /index' do
    it 'previews the plan of a trip that has no recorded path yet' do
      planned = create(:trip, user:, path: nil, distance: nil, started_at: 1.day.from_now, ended_at: 2.days.from_now)
      day = planned.planned_days.create!(date: planned.started_at.to_date, position: 1)
      day.planned_stops.create!(name: 'Uffizi', position: 1, latitude: 43.768, longitude: 11.255)

      get trips_url

      card = Nokogiri::HTML(response.body).at_css("#trip-#{planned.id}")
      expect(card.at_css('[data-trip-maplibre-preview-plan-value]')).to be_present
      expect(card.text).to include('Plan')
    end

    it 'renders a successful response' do
      get trips_url
      expect(response).to be_successful
    end

    it 'lists trips shared by the family without loading their paths' do
      owner = create(:user)
      family = create(:family, creator: owner)
      create(:family_membership, :owner, family:, user: owner)
      create(:family_membership, family:, user:)
      shared = create(:trip, user: owner, path: 'LINESTRING(13.4 52.5, 13.45 52.52)')
      create(:shared_link, user: owner, resource_type: :trip, resource_id: shared.id,
                           settings: { 'audience' => 'family', 'family_id' => family.id, 'show_route' => true })

      queries = capture_sql { get trips_url }

      expect(response.body).to include(shared.name)
      expect(queries.grep(/FROM "trips"/).none? { |sql| sql.include?('"trips".*') || sql.include?('"trips"."path"') })
        .to be(true)
    end

    it 'previews recorded routes from tiles without loading the path' do
      trip = create(:trip, user:, path: 'LINESTRING(13.4 52.5, 13.45 52.52, 13.5 52.55)')

      queries = capture_sql { get trips_url }

      card = Nokogiri::HTML(response.body).at_css("#trip-#{trip.id} [data-controller='trip-maplibre-preview']")
      expect(card['data-trip-maplibre-preview-path-value']).to be_nil
      expect(card['data-trip-maplibre-preview-tiles-url-value']).to start_with("/api/v1/tiles/trips/#{trip.id}/")
      expect(card['data-trip-maplibre-preview-cache-scope-value']).to eq(user.client_cache_scope)
      expect(JSON.parse(card['data-trip-maplibre-preview-bounds-value'])).to eq([[13.4, 52.5], [13.5, 52.55]])
      expect(response.body).not_to include('13.45')
      expect(queries.grep(/FROM "trips"/).none? { |sql| sql.include?('"trips".*') || sql.include?('"trips"."path"') })
        .to be(true)
    end

    describe 'Trip Detection hints' do
      def long_absence_hint(days = 90)
        I18n.t('trip_detection.hints.long_absence', duration: I18n.t('trips.trip.day_count', count: days))
      end

      it 'asks for a Home when detection is on and there is none' do
        get trips_path
        expect(response.body).to include(I18n.t('trip_detection.hints.no_home'))
        expect(Nokogiri::HTML(response.body).at_css('[role="status"] a[href="/places"]')).to be_present
      end

      it 'explains that a Home tag on a Place does not set the Home' do
        tag = create(:tag, user:, name: 'home')
        Tagging.create!(tag:, taggable: create(:place, user:, name: 'Casa'))
        get trips_path
        expect(response.body).to include(
          ERB::Util.html_escape(I18n.t('trip_detection.hints.tagged_home', place: 'Casa', tag: 'home'))
        )
        expect(response.body).not_to include(I18n.t('trip_detection.hints.no_home'))
        link = Nokogiri::HTML(response.body).at_css('[role="status"] a')
        expect(link['href']).to eq(places_path(tag_ids: [tag.id]))
        expect(link.text.strip).to eq(I18n.t('trip_detection.hints.tagged_home_link', tag: 'home'))
      end

      it 'escapes the Place and tag names in the Home tag hint' do
        tag = create(:tag, user:, name: 'Home')
        Tagging.create!(tag:, taggable: create(:place, user:, name: '<b>Casa</b>'))
        get trips_path
        hint = Nokogiri::HTML(response.body).at_css('[data-testid="trip-detection-hint"]')
        expect(hint.at_css('b')).to be_nil
        expect(hint.text).to include('<b>Casa</b>')
      end

      it 'keeps the plain Places link on the long-absence hint next to the Home tag hint' do
        tag = create(:tag, user:, name: 'Home')
        Tagging.create!(tag:, taggable: create(:place, user:, name: 'Casa'))
        user.update!(settings: user.settings.merge('trip_detection_long_absence' => true))
        get trips_path
        links = Nokogiri::HTML(response.body).css('[data-testid="trip-detection-hint"] a').map { |a| a['href'] }
        expect(links).to eq([places_path(tag_ids: [tag.id]), places_path])
      end

      it 'recognises a Home tag named in another language' do
        tag = create(:tag, user:, name: 'Zuhause')
        Tagging.create!(tag:, taggable: create(:place, user:, name: 'Wohnung'))
        get trips_path
        expect(response.body).to include(
          ERB::Util.html_escape(I18n.t('trip_detection.hints.tagged_home', place: 'Wohnung', tag: 'Zuhause'))
        )
      end

      it 'asks for a Home when the only Place with the Home tag is archived' do
        tag = create(:tag, user:, name: 'Home')
        Tagging.create!(tag:, taggable: create(:place, user:, name: 'Old flat', archived_at: Time.current))
        get trips_path
        expect(response.body).to include(I18n.t('trip_detection.hints.no_home'))
        expect(response.body).not_to include('Old flat')
      end

      it 'shows no hint once there is a Home' do
        create(:home, user:, place: create(:place, user:))
        get trips_path
        expect(response.body).not_to include(I18n.t('trip_detection.hints.no_home'))
      end

      it 'shows no hint when detection is off' do
        user.update!(settings: user.settings.merge('trip_detection_enabled' => false,
                                                   'trip_detection_long_absence' => true))
        get trips_path
        expect(response.body).not_to include(I18n.t('trip_detection.hints.no_home'))
        expect(response.body).not_to include(long_absence_hint)
      end

      it 'explains a skipped long absence' do
        create(:home, user:, place: create(:place, user:))
        user.update!(settings: user.settings.merge('trip_detection_long_absence' => true))
        get trips_path
        expect(response.body).to include(long_absence_hint)
      end

      it 'uses the singular unit when the limit is one day' do
        user.update!(settings: user.settings.merge('trip_detection_max_days' => 1,
                                                   'trip_detection_long_absence' => true))
        get trips_path
        hint = Nokogiri::HTML(response.body).css('[data-testid="trip-detection-hint"]').text
        expect(hint).to match(/1 day\b/)
      end

      it 'shows the personal limit in the long-absence hint' do
        user.update!(settings: user.settings.merge('trip_detection_max_days' => 60,
                                                   'trip_detection_long_absence' => true))
        get trips_path
        expect(response.body).to include(long_absence_hint(60))
        expect(long_absence_hint(60)).to include('60')
      end
    end

    it 'filters the list by origin' do
      create(:trip, user:, name: 'Planned by hand')
      create(:trip, user:, name: 'Found on its own', origin: :detected)

      get trips_path(origin: 'detected')

      names = Nokogiri::HTML(response.body).css('[data-testid="trip-card-name"]').map { _1.text.strip }
      expect(names).to eq(['Found on its own'])
      expect(Nokogiri::HTML(response.body).at_css('select[name="origin"] option[selected]')['value']).to eq('detected')
    end

    context 'when trip path is not yet calculated' do
      let!(:trip_without_path) { create(:trip, user:, path: nil, distance: nil) }

      it 'renders a successful response with loading state' do
        get trips_url
        expect(response).to be_successful
        expect(response.body).to include('Calculating...')
      end
    end
  end

  describe 'GET /show' do
    let(:trip) { create(:trip, :with_points, user:) }

    it 'renders a successful response' do
      get trip_url(trip)

      expect(response).to be_successful
    end

    it 'hands the poster studio a trip stats line from the stored distance' do
      trip.update_columns(distance: 27_430)

      get trip_url(trip)

      studio = Nokogiri::HTML(response.body).at_css('#poster-studio')
      expect(studio['data-poster-studio-editor-stats-label-value']).to eq('27.4 km')
      toggle = studio.at_css('[data-poster-studio-editor-target="statsToggle"]')
      expect(toggle).to be_present
      expect(toggle['checked']).to be_nil
    end

    it 'hands the replay speed the user distance unit' do
      user.update!(settings: user.settings.merge('maps' => { 'distance_unit' => 'mi' }))

      get trip_url(trip)

      map = Nokogiri::HTML(response.body).at_css('[data-controller~="trip-maplibre"]')
      expect(map['data-trip-maplibre-distance-unit-value']).to eq('mi')
    end

    it 'offers no stats block before the trip distance is calculated' do
      trip.update_columns(distance: nil)

      get trip_url(trip)

      studio = Nokogiri::HTML(response.body).at_css('#poster-studio')
      expect(studio.at_css('[data-poster-studio-editor-target="statsToggle"]')).to be_nil
    end

    it 'does not load the unused raw point coordinate projection' do
      queries = capture_sql { get trip_url(trip) }

      expect(
        queries.none? { |sql| sql.include?('ST_Y(lonlat::geometry)') && sql.include?('"points"."battery"') }
      ).to be(true)
    end

    it 'draws the route from tiles instead of embedding the path' do
      coordinates = Array.new(50_000) { |i| "#{13 + (i * 0.00001)} #{52 + (i * 0.00001)}" }
      Trip.where(id: trip.id).update_all(['path = ST_GeomFromText(?, 4326)', "LINESTRING(#{coordinates.join(', ')})"])

      get trip_url(trip)

      wrapper = Nokogiri::HTML(response.body).at_css('[data-controller="trip-maplibre"]')
      expect(wrapper.key?('data-trip-maplibre-path-data-value')).to be(false)
      expect(wrapper['data-trip-maplibre-tiles-url-value'])
        .to start_with("/api/v1/tiles/trips/#{trip.id}/{z}/{x}/{y}.mvt")
      expect(JSON.parse(wrapper['data-trip-maplibre-day-keys-value'])).not_to be_empty
      bounds = JSON.parse(wrapper['data-trip-maplibre-full-bounds-value'])
      expect(bounds.map { |pair| pair.map { _1.round(5) } }).to eq([[13.0, 52.0], [13.49999, 52.49999]])
      expect(response.body).not_to include('13.00001')
      expect(response.body.bytesize).to be < 400_000
    end

    it "lists no days before a Lite user's data window" do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      user.update!(plan: :lite)
      old = 2.years.ago.change(hour: 10)
      old_trip = create(:trip, user:, started_at: old.beginning_of_day, ended_at: old.end_of_day,
                               path: 'LINESTRING(13.4 52.5, 13.5 52.55)', skip_calculation_enqueue: true)
      create(:point, user:, timestamp: old.to_i, lonlat: 'POINT(13.4 52.5)')

      get trip_url(old_trip)

      wrapper = Nokogiri::HTML(response.body).at_css('[data-controller="trip-maplibre"]')
      expect(JSON.parse(wrapper['data-trip-maplibre-day-keys-value'])).to eq([])
    end

    it 'renders the recalculate button' do
      get trip_url(trip)

      expect(response.body).to include('Recalculate')
    end

    it 'renders header edit and delete actions' do
      get trip_url(trip)

      expect(response.body).to include(edit_trip_path(trip))
      expect(response.body).to include('Delete this trip')
    end

    it 'renders a read-only itinerary for a TREK-managed trip' do
      stub_host_addresses('trek.example.test', '93.184.216.34')
      source = create(:trip_source, user:)
      trip.update!(trip_source: source, source_identifier: '12', source_status: :active)
      day = trip.planned_days.create!(date: trip.started_at.to_date, position: 1, title: 'Arrival')
      day.planned_stops.create!(name: 'Uffizi', position: 1, transport_mode: 'walk', duration_minutes: 90)
      day.planned_day_notes.create!(position: 1, body: 'Bring the tickets', noted_at: '09:00')
      trip.planned_reservations.create!(
        planned_day: day, title: 'LH 1234', status: 'confirmed', notes: 'Online check-in'
      )
      trip.planned_reservations.create!(title: 'Train 987', location: 'Florence')
      trip.planned_accommodations.create!(
        name: 'Hotel Roma', starts_on: trip.started_at.to_date, ends_on: trip.ended_at.to_date
      )

      get trip_url(trip)

      expect(response.body).to include('Plan from TREK')
      expect(response.body).to include('Uffizi')
      expect(response.body).to include('Bring the tickets')
      expect(response.body).to include('LH 1234')
      expect(response.body).to include('Train 987')
      expect(response.body).to include('Walk')
      expect(response.body).to include('90 min')
      expect(response.body).to include('Confirmed')
      expect(response.body).to include('Hotel Roma')
    end

    it 'says when a TREK plan was synced and links back to the trip in TREK' do
      stub_host_addresses('trek.example.test', '93.184.216.34')
      source = create(:trip_source, user:)
      trip.update!(trip_source: source, source_identifier: '12', source_status: :active,
                   source_synced_at: 5.minutes.ago)
      day = trip.planned_days.create!(date: trip.started_at.to_date, position: 1)
      day.planned_stops.create!(name: 'Uffizi', position: 1, transport_mode: 'walking')

      get trip_url(trip)

      expect(response.body).to include('Synced 5 minutes ago')
      expect(response.body).to include('href="https://trek.example.test/trips/12"')
      expect(response.body).to include('Day 1')
      expect(response.body).to include('Walking')
      expect(response.body).not_to include('Managed by TREK')
    end

    it 'keeps the trip actions above the TREK plan and lists travellers in the plan header' do
      trip.update!(source_identifier: '12', source_status: :active)
      day = trip.planned_days.create!(date: trip.started_at.to_date, position: 1)
      day.planned_stops.create!(name: 'Uffizi', position: 1)
      trip.planned_travellers.create!(name: 'Ada', owner: true)

      get trip_url(trip)
      body = response.body

      expect(body.index('data-trip-maplibre-target="replayToggleBtn"')).to be < body.index('Plan from TREK')
      expect(body.index('Plan from TREK')).to be < body.index('Ada')
      expect(body.index('Ada')).to be < body.index('Day 1')
    end

    it 'shows TREK day notes in the day note, and in the plan only when the day note differs' do
      trip.update!(source_identifier: '12', source_status: :active)
      first = trip.planned_days.create!(date: trip.started_at.to_date, position: 1, notes: 'Synced into Dawarich')
      second = trip.planned_days.create!(date: trip.started_at.to_date + 1, position: 2, notes: 'Only in the plan')
      [first, second].each { |day| day.planned_stops.create!(name: 'Uffizi', position: 1) }
      trip.notes.create!(user:, date: first.date, body: 'Synced into Dawarich',
                         source_digest: Note.body_digest('Synced into Dawarich'))
      trip.notes.create!(user:, date: second.date, body: 'My own words')

      get trip_url(trip)
      plan = response.body[%r{<section class="mb-6 rounded-lg border[\s\S]*?</section>}]

      expect(plan).not_to include('Synced into Dawarich')
      expect(plan).to include('Only in the plan')
      expect(response.body).to include('Synced into Dawarich')
    end

    it 'shows a finished trip without recorded locations as empty rather than calculating' do
      empty_trip = create(:trip, user:, path: nil, started_at: 3.days.ago, ended_at: 2.days.ago)

      get trip_url(empty_trip)

      expect(response.body).to include('No locations were recorded during this trip.')
      expect(response.body).not_to include('Trip path is being calculated...')
    end

    it 'keeps showing progress while a trip with recorded locations is calculated' do
      calculating = create(:trip, :with_points, user:, path: nil)

      get trip_url(calculating)

      expect(response.body).to include('Trip path is being calculated...')
    end

    it 'keeps a disconnected TREK itinerary visible' do
      trip.update!(source_status: :stopped)
      day = trip.planned_days.create!(date: trip.started_at.to_date, position: 1, title: 'Arrival')
      day.planned_stops.create!(name: 'Uffizi', position: 1)

      get trip_url(trip)

      expect(response.body).to include('Plan from TREK')
      expect(response.body).to include('Sync stopped')
      expect(response.body).to include('Uffizi')
    end

    it 'shows a future TREK trip as planned instead of permanently calculating its path' do
      stub_host_addresses('trek.example.test', '93.184.216.34')
      source = create(:trip_source, user:)
      trip.update!(
        trip_source: source,
        source_identifier: '12',
        source_status: :active,
        started_at: 1.day.from_now,
        ended_at: 2.days.from_now,
        path: nil
      )

      expect { get trip_url(trip) }.not_to have_enqueued_job(Trips::CalculateAllJob)

      expect(response.body).to include('This planned trip has not started yet.')
      expect(response.body).not_to include('Trip path is being calculated...')
    end

    it 'draws the plan of a future TREK trip on the map, with stops that fly the map to them' do
      trip.update!(source_identifier: '12', source_status: :active, path: nil,
                   started_at: 1.day.from_now, ended_at: 3.days.from_now)
      day = trip.planned_days.create!(date: trip.started_at.to_date, position: 1)
      day.planned_stops.create!(name: 'Uffizi', position: 1, latitude: 43.768, longitude: 11.255)
      day.planned_stops.create!(name: 'Somewhere', position: 2)

      get trip_url(trip)
      page = Nokogiri::HTML(response.body)

      map = page.at_css('[data-testid="trip-plan-map"]')
      expect(JSON.parse(map['data-trip-maplibre-preview-plan-value'])['features'].first['properties'])
        .to include('name' => 'Uffizi', 'number' => 1)
      expect(map['data-trip-maplibre-preview-numbered-value']).to eq('true')
      expect(response.body).to include('Planned route')
      expect(page.at_css('button[data-controller="trip-plan-focus"]').text.strip).to eq('Uffizi')
      expect(page.css('button[data-controller="trip-plan-focus"]').size).to eq(1)
    end

    it 'offers the plan as a toggle over the recorded track of a past trip' do
      day = trip.planned_days.create!(date: trip.started_at.to_date, position: 1)
      day.planned_stops.create!(name: 'Uffizi', position: 1, latitude: 43.768, longitude: 11.255)

      get trip_url(trip)
      page = Nokogiri::HTML(response.body)

      expect(page.at_css('[data-testid="trip-plan-map"]')).to be_nil
      plan = page.at_css('[data-controller="trip-maplibre"]')['data-trip-maplibre-plan-value']
      expect(JSON.parse(plan)['features'].first['properties']).to include('name' => 'Uffizi')
      expect(page.at_css('[data-testid="trip-plan-toggle"]')['data-action']).to eq('click->trip-maplibre#togglePlan')
      expect(page.at_css('button[data-controller="trip-plan-focus"]').text.strip).to eq('Uffizi')
    end

    it 'offers no plan toggle for a trip without a plan' do
      get trip_url(trip)
      page = Nokogiri::HTML(response.body)

      expect(page.at_css('[data-testid="trip-plan-toggle"]')).to be_nil
      expect(page.at_css('[data-controller="trip-maplibre"]')['data-trip-maplibre-plan-value']).to be_nil
    end

    it 'keeps a disconnected future TREK trip in its planned state' do
      trip.update!(
        source_identifier: '12',
        source_status: :stopped,
        started_at: 1.day.from_now,
        ended_at: 2.days.from_now,
        path: nil
      )

      expect { get trip_url(trip) }.not_to have_enqueued_job(Trips::CalculateAllJob)

      expect(response.body).to include('This planned trip has not started yet.')
      expect(response.body).not_to include('Trip path is being calculated...')
    end

    describe 'poster studio' do
      it 'renders the studio without date controls' do
        get trip_url(trip)

        expect(response.body).to include('id="poster-studio"')
        expect(response.body).not_to include('data-poster-studio-editor-target="dateStart"')
      end

      it 'passes the trip name to the map controller' do
        get trip_url(trip)

        expect(response.body).to include("data-trip-maplibre-trip-name-value=\"#{trip.name}\"")
      end

      it 'renders an enabled poster button when the path exists' do
        get trip_url(trip)

        button = Nokogiri::HTML(response.body).at_css('[data-trip-maplibre-target="posterBtn"]')
        expect(button).to be_present
        expect(button['disabled']).to be_nil
      end

      it 'offers poster and video studios as named icons beside the other trip actions' do
        get trip_url(trip)

        page = Nokogiri::HTML(response.body)
        actions = page.at_css('[data-testid="trip-header-actions"]')
        poster = actions.at_css('[data-trip-maplibre-target="posterBtn"]')
        video = actions.at_css('[data-action="click->trip-maplibre#openVideoStudio"]')
        expect(poster['aria-label']).to eq('Create a poster of this trip')
        expect(video['aria-label']).to eq('Create a replay video of this trip')
        expect(page.css('[data-trip-maplibre-target="posterBtn"]').size).to eq(1)
        expect(page.css('[data-action="click->trip-maplibre#openVideoStudio"]').size).to eq(1)
      end

      it 'renders a disabled poster button while the path is calculating' do
        trip.update_columns(path: nil)

        get trip_url(trip)

        button = Nokogiri::HTML(response.body).at_css('[data-trip-maplibre-target="posterBtn"]')
        expect(button['disabled']).to be_present
        expect(button['title']).to eq('Available once the trip route is calculated')
      end

      it 'renders the poster gallery list' do
        create(:poster, user:)

        get trip_url(trip)

        expect(response.body).to include('poster-gallery-list')
      end
    end

    context 'with photos grouped by day' do
      let(:photo) do
        { id: 7, url: '/api/v1/photos/7/thumbnail.jpg?api_key=x&source=immich',
          source: 'immich', orientation: 'landscape' }
      end

      before do
        allow_any_instance_of(Trip).to receive(:photos_by_day)
          .and_return({ Date.new(2024, 11, 28) => [photo] })
      end

      it "renders a day's photos inside that day's collapse" do
        get trip_url(trip)

        day = Nokogiri::HTML(response.body).at_css("details[data-day-key='2024-11-28']")
        expect(day.at_css("img[src='#{photo[:url]}']")).to be_present
      end

      it 'renders photo thumbnails only inside day collapses (no flat bottom grid)' do
        get trip_url(trip)

        imgs = Nokogiri::HTML(response.body).css("img[src*='/api/v1/photos/']")
        expect(imgs).to be_present
        expect(imgs).to all(satisfy { |img| img.ancestors('details').any? })
      end
    end

    it 'computes day stats with PostGIS (no Ruby Geocoder fallback)' do
      allow(Geocoder::Calculations).to receive(:distance_between).and_call_original

      get trip_url(trip)

      expect(response).to be_successful
      expect(Geocoder::Calculations).not_to have_received(:distance_between)
    end

    it 'refreshes cached day stats when the recording gap setting changes' do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      user.update!(settings: user.settings.merge('minutes_between_routes' => 60, 'timezone' => 'UTC'))
      recorded_trip = create(:trip, user:, started_at: Time.utc(2026, 1, 1, 23), ended_at: Time.utc(2026, 1, 3))
      midnight = Time.utc(2026, 1, 2)
      { 'phone' => [-10, 30, 35, 40], 'watch' => [5, 10] }.each do |device, minutes|
        minutes.each do |minute|
          create(:point, user:, tracker_id: device, timestamp: (midnight + minute.minutes).to_i,
                         latitude: 52, longitude: 13 + minute * 0.001)
        end
      end

      get trip_url(recorded_trip)

      day = Nokogiri::HTML(response.body).at_css("details[data-day-key='2026-01-02'] summary")
      expect(day.text).to include('00:30')
      expect(day.text).not_to include('00:05')

      user.update!(settings: user.settings.merge('minutes_between_routes' => 10))
      get trip_url(recorded_trip)

      day = Nokogiri::HTML(response.body).at_css("details[data-day-key='2026-01-02'] summary")
      expect(day.text).to include('00:05')
      expect(day.text).not_to include('00:30')
    end

    context 'when the user timezone is not UTC' do
      before { user.update!(settings: user.settings.merge('timezone' => 'Europe/Berlin')) }

      let(:boundary_trip) do
        create(:trip, user:, started_at: Time.utc(2025, 1, 15), ended_at: Time.utc(2025, 1, 16, 23, 59, 59))
      end

      it 'buckets a point just after local midnight into its correct local day' do
        create(:point, user:, timestamp: Time.utc(2025, 1, 15, 12, 0).to_i, latitude: 52.0, longitude: 13.0)
        create(:point, user:, timestamp: Time.utc(2025, 1, 15, 23, 30).to_i, latitude: 52.6, longitude: 13.4)

        get trip_url(boundary_trip)

        day = Nokogiri::HTML(response.body).at_css("details[data-day-key='2025-01-16']")
        expect(day.text).to include('00:30')
        expect(day.text).not_to include('No data')
      end

      it 'renders successfully when the timezone is a non-IANA ActiveSupport name' do
        user.update!(settings: user.settings.merge('timezone' => 'Berlin'))
        create(:point, user:, timestamp: Time.utc(2025, 1, 15, 12, 0).to_i, latitude: 52.0, longitude: 13.0)

        get trip_url(boundary_trip)

        expect(response).to be_successful
      end
    end
  end

  describe 'GET /new' do
    it 'renders a successful response' do
      get new_trip_url

      expect(response).to be_successful
    end

    it 'cancels back to the trips list' do
      get new_trip_url

      form = Nokogiri::HTML(response.body).at_css("form[action='#{trips_path}']")
      expect(form.at_css("a[href='#{trips_path}']").text.strip).to eq('Cancel')
    end

    context 'when user is inactive' do
      before do
        user.update(status: :inactive, active_until: 1.day.ago)
      end

      it 'redirects to the root path' do
        get new_trip_url

        expect(response).to redirect_to(root_path)
        expect(flash[:notice]).to eq('Your account is not active.')
      end
    end
  end

  describe 'GET /edit' do
    let(:trip) { create(:trip, :with_points, user:) }

    it 'renders a successful response' do
      get edit_trip_url(trip)

      expect(response).to be_successful
    end

    it 'does not load the unused raw point coordinate projection' do
      queries = capture_sql { get edit_trip_url(trip) }

      expect(
        queries.none? { |sql| sql.include?('ST_Y(lonlat::geometry)') && sql.include?('"points"."battery"') }
      ).to be(true)
    end

    it 'previews the saved route from tiles' do
      trip.update_columns(path: 'LINESTRING(13.4 52.5, 13.45 52.52, 13.5 52.55)')

      get edit_trip_url(trip)

      preview = Nokogiri::HTML(response.body).at_css("[data-controller='trip-maplibre-preview']")
      expect(preview['data-trip-maplibre-preview-path-value']).to be_nil
      expect(preview['data-trip-maplibre-preview-tiles-url-value']).to start_with("/api/v1/tiles/trips/#{trip.id}/")
      expect(JSON.parse(preview['data-trip-maplibre-preview-bounds-value'])).to eq([[13.4, 52.5], [13.5, 52.55]])
      expect(response.body).not_to include('13.45')
    end

    it 'ends the form with saving and cancelling back to the trip' do
      get edit_trip_url(trip)

      form = Nokogiri::HTML(response.body).at_css("form[action='#{trip_path(trip)}']")
      expect(form.at_css('input[type=submit].btn.btn-primary')).to be_present
      expect(form.at_css("a[href='#{trip_path(trip)}']").text.strip).to eq('Cancel')
    end

    it 'keeps the name and dates of a TREK-managed trip read-only and says where to change them' do
      stub_host_addresses('trek.example.test', '93.184.216.34')
      trip.update!(trip_source: create(:trip_source, user:), source_identifier: '12', source_status: :active)

      get edit_trip_url(trip)
      page = Nokogiri::HTML(response.body)

      %w[trip_name trip_started_at trip_ended_at].each do |field|
        expect(page.at_css("##{field}")['readonly']).to be_present
      end
      expect(response.body).to include('https://trek.example.test/trips/12')
    end

    it 'lets a stopped TREK trip be edited freely' do
      trip.update!(source_identifier: '12', source_status: :stopped)

      get edit_trip_url(trip)

      expect(Nokogiri::HTML(response.body).at_css('#trip_name')['readonly']).to be_nil
    end
  end

  describe 'POST /create' do
    context 'with valid parameters' do
      it 'creates a new Trip' do
        expect do
          post trips_url, params: { trip: valid_attributes }
        end.to change(Trip, :count).by(1)
      end

      it 'redirects to the created trip' do
        post trips_url, params: { trip: valid_attributes }
        expect(response).to redirect_to(trip_url(Trip.last))
      end

      context 'when user is inactive' do
        before do
          user.update(status: :inactive, active_until: 1.day.ago)
        end

        it 'redirects to the root path' do
          post trips_url, params: { trip: valid_attributes }

          expect(response).to redirect_to(root_path)
          expect(flash[:notice]).to eq('Your account is not active.')
        end
      end
    end

    context 'with invalid parameters' do
      it 'does not create a new Trip' do
        expect do
          post trips_url, params: { trip: invalid_attributes }
        end.to change(Trip, :count).by(0)
      end

      it "renders a response with 422 status (i.e. to display the 'new' template)" do
        post trips_url, params: { trip: invalid_attributes }
        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  describe 'PATCH /update' do
    context 'with valid parameters' do
      let(:new_attributes) do
        {
          name: 'Updated Trip Name',
          description: 'Changed trip notes'
        }
      end
      let(:trip) { create(:trip, :with_points, user:) }

      it 'updates the requested trip' do
        patch trip_url(trip), params: { trip: new_attributes }
        trip.reload

        expect(trip.name).to eq('Updated Trip Name')
        expect(trip.description.body.to_plain_text).to eq('Changed trip notes')
        expect(trip.description).to be_an(ActionText::RichText)
      end

      it 'redirects to the trip' do
        patch trip_url(trip), params: { trip: new_attributes }
        trip.reload

        expect(response).to redirect_to(trip_url(trip))
      end

      it 'marks a Detected Trip as edited' do
        trip = create(:trip, user:, origin: :detected)
        patch trip_path(trip), params: { trip: { name: 'Portugal with Anna' } }

        expect(trip.reload).to have_attributes(user_edited_at: be_present, origin: 'detected')
      end

      it 'lets a Detected Trip take the exact period of another Detected Trip' do
        other = create(:trip, user:, origin: :detected)
        trip = create(:trip, user:, origin: :detected, started_at: 2.months.ago, ended_at: 1.month.ago)

        patch trip_path(trip), params: { trip: { started_at: other.started_at, ended_at: other.ended_at } }

        expect(response).to redirect_to(trip_url(trip))
        expect(trip.reload).to have_attributes(started_at: other.started_at, ended_at: other.ended_at)
      end
    end

    context 'with invalid parameters' do
      let(:trip) { create(:trip, :with_points, user:) }

      it 'renders a response with 422 status' do
        patch trip_url(trip), params: { trip: invalid_attributes }
        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  describe 'DELETE /destroy' do
    let!(:trip) { create(:trip, :with_points, user:) }

    it 'destroys the requested trip' do
      expect do
        delete trip_url(trip)
      end.to change(Trip, :count).by(-1)
    end

    it 'redirects to the trips list' do
      delete trip_url(trip)

      expect(response).to redirect_to(trips_url)
    end

    it 'dismisses the period when a Detected Trip is deleted' do
      detected = create(:trip, user:, origin: :detected, started_at: 2.months.ago, ended_at: 1.month.ago)

      expect { delete trip_path(detected) }.to change(user.trip_detection_dismissals, :count).by(1)
      expect(Trip.exists?(detected.id)).to be(false)
    end
  end

  describe 'privacy zones on the trip page' do
    let(:owner) { create(:user, settings: { 'timezone' => 'UTC' }) }
    let(:trip) do
      create(:trip, user: owner, started_at: Time.utc(2026, 4, 1), ended_at: Time.utc(2026, 4, 14),
                    skip_calculation_enqueue: true)
    end

    before do
      sign_in owner
      home = create(:place, user: owner, latitude: 60.0, longitude: 10.0, lonlat: 'POINT(10.0 60.0)')
      create(:tagging, tag: create(:tag, user: owner, privacy_radius_meters: 1_000), taggable: home)
      create(:point, user: owner, lonlat: 'POINT(10.0 60.0)', timestamp: Time.utc(2026, 4, 2, 9).to_i)
      create(:point, user: owner, lonlat: 'POINT(11.0 61.0)', timestamp: Time.utc(2026, 4, 2, 10).to_i)
      create(:point, user: owner, lonlat: 'POINT(11.5 61.5)', timestamp: Time.utc(2026, 4, 2, 11).to_i)
      create(:point, user: owner, lonlat: 'POINT(12.0 62.0)', timestamp: Time.utc(2026, 4, 3, 10).to_i)
    end

    it 'never starts a day, or fits the map, inside a privacy zone' do
      get trip_path(trip)

      data = Nokogiri::HTML(response.body).at_css('[data-controller~="trip-maplibre"]')
      expect(JSON.parse(data['data-trip-maplibre-day-endpoints-value'])['2026-04-02'])
        .to eq('first' => [11.0, 61.0], 'last' => [11.5, 61.5])
      expect(JSON.parse(data['data-trip-maplibre-day-bounds-value'])['2026-04-02']).to eq([[11.0, 61.0], [11.5, 61.5]])
      expect(JSON.parse(data['data-trip-maplibre-full-bounds-value'])).to eq([[11.0, 61.0], [12.0, 62.0]])
    end

    it 'fits trip previews to the route outside the zone' do
      trip.update_columns(path: 'SRID=4326;LINESTRING(10.0 60.0, 11.0 61.0)')

      get trips_path
      card_bounds = Nokogiri::HTML(response.body).at_css("#map-#{trip.id}")['data-trip-maplibre-preview-bounds-value']
      get edit_trip_path(trip)
      form_bounds = Nokogiri::HTML(response.body).at_css('[data-controller~="trip-maplibre-preview"]')
                            .attribute('data-trip-maplibre-preview-bounds-value').value

      [card_bounds, form_bounds].each do |bounds|
        (min_lon, min_lat), (max_lon, max_lat) = JSON.parse(bounds)
        expect(Geocoder::Calculations.distance_between([60.0, 10.0], [min_lat, min_lon], units: :km)).to be >= 0.99
        expect([max_lon, max_lat]).to eq([11.0, 61.0])
      end
    end

    it 'gives the trip page empty full bounds when every point lies inside the zone' do
      Point.where(user: owner).where.not(lonlat: 'POINT(10.0 60.0)').delete_all

      get trip_path(trip)

      data = Nokogiri::HTML(response.body).at_css('[data-controller~="trip-maplibre"]')
      expect(data['data-trip-maplibre-full-bounds-value']).to eq('[]')
    end

    it 'gives a trip preview empty bounds when the whole route lies inside the zone' do
      trip.update_columns(path: 'SRID=4326;LINESTRING(10.0 60.0, 10.001 60.001)')

      get trips_path

      expect(Nokogiri::HTML(response.body).at_css("#map-#{trip.id}")['data-trip-maplibre-preview-bounds-value'])
        .to eq('[]')
    end

    it 'keys the route tile URL by the zone fingerprint' do
      get trip_path(trip)

      data = Nokogiri::HTML(response.body).at_css('[data-controller~="trip-maplibre"]')
      expect(data['data-trip-maplibre-tiles-url-value'])
        .to end_with("&pz=#{Maps::PrivacyZoneMasker.new(owner).fingerprint}")
    end
  end
end
