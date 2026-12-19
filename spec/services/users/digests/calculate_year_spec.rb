# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::CalculateYear do
  describe '#call' do
    subject(:calculate_digest) { described_class.new(user.id, year).call }

    let(:user) { create(:user) }
    let(:year) { 2024 }

    it 'orders countries alphabetically when their city counts tie' do
      create(:stat, user: user, year: year, month: 1, toponyms: [
               { 'country' => 'Germany', 'cities' => [] },
               { 'country' => 'Spain', 'cities' => [{ 'city' => 'Madrid' }] },
               { 'country' => 'Belgium', 'cities' => [] },
               { 'country' => 'France', 'cities' => [{ 'city' => 'Paris' }] }
             ])

      expect(calculate_digest.toponyms.pluck('country')).to eq(%w[France Spain Belgium Germany])
    end

    it 'retains countries whose monthly toponyms have no qualifying cities' do
      create(:stat, user: user, year: year, month: 1, toponyms: [
               { 'country' => 'Germany', 'cities' => [] },
               { 'country' => 'France', 'cities' => [{ 'city' => 'Paris' }] }
             ])
      create(:stat, user: user, year: year, month: 2, toponyms: [
               { 'country' => 'Germany', 'cities' => [] }
             ])

      digest = calculate_digest

      expect(digest.toponyms).to contain_exactly(
        { 'country' => 'Germany', 'cities' => [] },
        { 'country' => 'France', 'cities' => [{ 'city' => 'Paris' }] }
      )
      expect(digest.countries_count).to eq(2)
      expect(digest.cities_count).to eq(1)
    end

    context 'when user has no stats for the year' do
      it 'returns nil' do
        expect(calculate_digest).to be_nil
      end

      it 'does not create a digest' do
        expect { calculate_digest }.not_to(change { Users::Digest.count })
      end
    end

    context 'when the user timezone differs from the application timezone' do
      let(:user) { create(:user, settings: { 'timezone' => 'Pacific/Auckland' }) }

      before do
        create(:stat, user:, year: 2024, month: 1, distance: 1_000, toponyms: [])
        # Auckland is UTC+13 in summer: local January 1, January 2 (twice) and January 1, 2025.
        create(:point, user:, country_name: 'New Zealand', timestamp: Time.utc(2023, 12, 31, 12).to_i)
        create(:point, user:, country_name: 'New Zealand', timestamp: Time.utc(2024, 1, 1, 11, 30).to_i)
        create(:point, user:, country_name: 'New Zealand', timestamp: Time.utc(2024, 1, 2, 2).to_i)
        create(:point, user:, country_name: 'Fiji', timestamp: Time.utc(2024, 12, 31, 12).to_i)
      end

      it 'records the first local day, including points carrying only a country name' do
        expect(calculate_digest.travel_patterns['first_entry_dates']).to eq('New Zealand' => '2024-01-01')
      end

      it 'counts country days and year bounds in the user timezone' do
        countries = calculate_digest.time_spent_by_location['countries']

        expect(countries).to eq([{ 'name' => 'New Zealand', 'minutes' => 2 * 1440 }])
      end
    end

    context 'when travel patterns are computed for a user in another timezone' do
      let(:user) { create(:user, settings: { 'timezone' => 'Pacific/Auckland' }) }

      before do
        create(:stat, user:, year: 2024, month: 1, distance: 1_000, toponyms: [])
        # Local January 1, 2024 at 11:00 and local January 1, 2025 at 01:00.
        create(:point, user:, timestamp: Time.utc(2023, 12, 31, 22).to_i)
        create(:point, user:, timestamp: Time.utc(2024, 12, 31, 12).to_i)
      end

      it 'takes the year window in the user timezone' do
        expect(calculate_digest.travel_patterns['time_of_day']).to eq(
          'night' => 0, 'morning' => 100, 'afternoon' => 0, 'evening' => 0
        )
      end
    end

    context 'when user has stats for the year' do
      let!(:january_stat) do
        create(:stat, user: user, year: 2024, month: 1, distance: 50_000, toponyms: [
                 { 'country' => 'Germany', 'cities' => [
                   { 'city' => 'Berlin', 'stayed_for' => 480 },
                   { 'city' => 'Munich', 'stayed_for' => 240 }
                 ] }
               ])
      end

      let!(:february_stat) do
        create(:stat, user: user, year: 2024, month: 2, distance: 75_000, toponyms: [
                 { 'country' => 'France', 'cities' => [
                   { 'city' => 'Paris', 'stayed_for' => 360 }
                 ] }
               ])
      end

      it 'creates a yearly digest' do
        expect { calculate_digest }.to change { Users::Digest.count }.by(1)
      end

      it 'returns the created digest' do
        expect(calculate_digest).to be_a(Users::Digest)
      end

      it 'sets the correct year' do
        expect(calculate_digest.year).to eq(2024)
      end

      it 'sets the period type to yearly' do
        expect(calculate_digest.period_type).to eq('yearly')
      end

      it 'calculates total distance' do
        expect(calculate_digest.distance).to eq(125_000)
      end

      it 'aggregates countries with their cities' do
        toponyms = calculate_digest.toponyms

        countries = toponyms.map { |t| t['country'] }
        expect(countries).to contain_exactly('France', 'Germany')

        germany = toponyms.find { |t| t['country'] == 'Germany' }
        expect(germany['cities'].map { |c| c['city'] }).to contain_exactly('Berlin', 'Munich')

        france = toponyms.find { |t| t['country'] == 'France' }
        expect(france['cities'].map { |c| c['city'] }).to contain_exactly('Paris')
      end

      it 'counts a country whose cities list is empty' do
        create(:stat, user:, year: 2024, month: 3, distance: 1_000,
                      toponyms: [{ 'country' => 'Austria', 'cities' => [] }])

        digest = calculate_digest

        expect(digest.toponyms).to include({ 'country' => 'Austria', 'cities' => [] })
        expect(digest.countries_count).to eq(3)
      end

      it 'builds monthly distances' do
        expect(calculate_digest.monthly_distances['1']).to eq('50000')
        expect(calculate_digest.monthly_distances['2']).to eq('75000')
        expect(calculate_digest.monthly_distances['3']).to eq('0') # Missing month
      end

      it 'calculates time spent by location using hybrid day-based approach' do
        # Create points to test hybrid calculation
        # Jan 1: single country day (Germany) -> full 1440 minutes
        jan_1_10am = Time.zone.local(2024, 1, 1, 10, 0, 0).to_i
        jan_1_11am = Time.zone.local(2024, 1, 1, 11, 0, 0).to_i
        jan_1_12pm = Time.zone.local(2024, 1, 1, 12, 0, 0).to_i
        # Feb 1: single country day (France) -> full 1440 minutes
        feb_1_10am = Time.zone.local(2024, 2, 1, 10, 0, 0).to_i

        create(:point, user: user, timestamp: jan_1_10am, country_name: 'Germany', city: 'Berlin')
        create(:point, user: user, timestamp: jan_1_11am, country_name: 'Germany', city: 'Berlin')
        create(:point, user: user, timestamp: jan_1_12pm, country_name: 'Germany', city: 'Munich')
        create(:point, user: user, timestamp: feb_1_10am, country_name: 'France', city: 'Paris')

        countries = calculate_digest.time_spent_by_location['countries']
        cities = calculate_digest.time_spent_by_location['cities']

        # Germany: 1 full day = 1440 minutes
        germany_country = countries.find { |c| c['name'] == 'Germany' }
        expect(germany_country['minutes']).to eq(1440)

        # France: 1 full day = 1440 minutes
        france_country = countries.find { |c| c['name'] == 'France' }
        expect(france_country['minutes']).to eq(1440)

        # Cities: based on stayed_for from monthly stats (sum across months)
        expect(cities.first['name']).to eq('Berlin')
        expect(cities.first['minutes']).to eq(480)
      end

      it 'calculates all time stats' do
        expect(calculate_digest.all_time_stats['total_distance']).to eq('125000')
      end

      context 'with located points' do
        let(:germany) { create(:country, name: 'Germany', iso_a2: 'DE', iso_a3: 'DEU') }
        let(:france) { create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA') }
        let(:spain) { create(:country, name: 'Spain', iso_a2: 'ES', iso_a3: 'ESP') }
        let(:italy) { create(:country, name: 'Italy', iso_a2: 'IT', iso_a3: 'ITA') }

        before do
          january_stat.update!(flight_distance: 1_200)
          february_stat.update!(flight_distance: 800)
          create(:point, user:, country: germany, timestamp: Time.zone.local(2024, 1, 5, 10).to_i)
          create(:point, user:, country: germany, timestamp: Time.zone.local(2024, 1, 6, 10).to_i)
          create(:point, user:, country: france, timestamp: Time.zone.local(2024, 2, 5, 10).to_i)
          create(:point, user:, country: spain, velocity: '300', timestamp: Time.zone.local(2024, 3, 5, 10).to_i)
          create(:point, user:, country: italy, timestamp: Time.zone.local(2023, 12, 20, 10).to_i)
          create(:point, user: create(:user), country: italy, timestamp: Time.zone.local(2024, 4, 5, 10).to_i)
        end

        it 'stores the sorted ISO codes of countries visited in the year, flyovers excluded' do
          expect(calculate_digest.visited_country_codes).to eq(%w[DE FR])
        end

        it 'records the first observation per country, excluding anomalies, other users and flights' do
          create(:point, user:, country: germany, anomaly: true, timestamp: Time.utc(2024, 1, 3, 10).to_i)

          expect(calculate_digest.travel_patterns['first_entry_dates']).to eq(
            'Germany' => '2024-01-05', 'France' => '2024-02-05'
          )
        end

        it 'leaves out territories without an ISO code' do
          kosovo = create(:country, name: 'Kosovo', iso_a2: '-99', iso_a3: '-99')
          create(:point, user:, country: kosovo, timestamp: Time.zone.local(2024, 5, 5, 10).to_i)

          expect(calculate_digest.visited_country_codes).to eq(%w[DE FR])
        end

        it 'stores the flight distance summed over the monthly stats' do
          expect(calculate_digest.flight_distance).to eq(2_000)
        end
      end

      it 'stores no country codes when no point carries a country' do
        expect(calculate_digest.visited_country_codes).to eq([])
      end

      context 'when user visits same country across multiple months' do
        it 'counts each day as a full day for single-country days' do
          # Create hourly points across multiple days in March and July
          mar_start = Time.zone.local(2024, 3, 1, 10, 0, 0).to_i
          jul_start = Time.zone.local(2024, 7, 1, 10, 0, 0).to_i

          # Create 3 days of hourly points in March
          3.times do |day|
            3.times do |hour|
              timestamp = mar_start + (day * 24 * 60 * 60) + (hour * 60 * 60)
              create(:point, user: user, timestamp: timestamp, country_name: 'Germany', city: 'Berlin')
            end
          end

          # Create 3 days of hourly points in July
          3.times do |day|
            3.times do |hour|
              timestamp = jul_start + (day * 24 * 60 * 60) + (hour * 60 * 60)
              create(:point, user: user, timestamp: timestamp, country_name: 'Germany', city: 'Munich')
            end
          end

          # Create the monthly stats
          create(:stat, user: user, year: 2024, month: 3, distance: 10_000, toponyms: [
                   { 'country' => 'Germany', 'cities' => [
                     { 'city' => 'Berlin', 'stayed_for' => 14_400 }
                   ] }
                 ])

          create(:stat, user: user, year: 2024, month: 7, distance: 15_000, toponyms: [
                   { 'country' => 'Germany', 'cities' => [
                     { 'city' => 'Munich', 'stayed_for' => 14_400 }
                   ] }
                 ])

          digest = calculate_digest
          countries = digest.time_spent_by_location['countries']
          germany = countries.find { |c| c['name'] == 'Germany' }

          # Each single-country day = 1440 minutes
          # 6 days total (3 in March + 3 in July) = 6 * 1440 = 8640 minutes
          expect(germany['minutes']).to eq(6 * 1440)

          # Total should equal exactly 6 days
          total_days = germany['minutes'] / 1440.0
          expect(total_days).to eq(6)
        end
      end

      it 'leaves out the country of a fix flagged as an anomaly' do
        day = Time.zone.local(2024, 1, 2, 10, 0, 0).to_i
        create(:point, user: user, timestamp: day, country_name: 'Germany')
        create(:point, user: user, timestamp: day + 600, country_name: 'Poland', anomaly: true)

        countries = calculate_digest.time_spent_by_location['countries'].map { |country| country['name'] }

        expect(countries).not_to include('Poland')
      end

      context 'when there are large gaps between points on same day' do
        it 'still counts the full day for single-country day' do
          point_1 = Time.zone.local(2024, 1, 1, 10, 0, 0).to_i
          point_2 = Time.zone.local(2024, 1, 1, 12, 0, 0).to_i  # 2 hours later
          point_3 = Time.zone.local(2024, 1, 1, 18, 0, 0).to_i  # 6 hours later

          create(:point, user: user, timestamp: point_1, country_name: 'Germany')
          create(:point, user: user, timestamp: point_2, country_name: 'Germany')
          create(:point, user: user, timestamp: point_3, country_name: 'Germany')

          digest = calculate_digest
          germany = digest.time_spent_by_location['countries'].find { |c| c['name'] == 'Germany' }

          # Hybrid approach: single-country day = full 1440 minutes
          # regardless of gaps between points
          expect(germany['minutes']).to eq(1440)
        end
      end

      context 'when transitioning between countries on same day' do
        it 'calculates proportional time based on time spans' do
          # Multi-country day: Germany 10:00-10:30, France 11:00-11:30
          point_1 = Time.zone.local(2024, 1, 1, 10, 0, 0).to_i
          point_2 = Time.zone.local(2024, 1, 1, 10, 30, 0).to_i  # In Germany
          point_3 = Time.zone.local(2024, 1, 1, 11, 0, 0).to_i   # Now in France
          point_4 = Time.zone.local(2024, 1, 1, 11, 30, 0).to_i  # Still in France

          create(:point, user: user, timestamp: point_1, country_name: 'Germany')
          create(:point, user: user, timestamp: point_2, country_name: 'Germany')
          create(:point, user: user, timestamp: point_3, country_name: 'France')
          create(:point, user: user, timestamp: point_4, country_name: 'France')

          digest = calculate_digest
          countries = digest.time_spent_by_location['countries']

          germany = countries.find { |c| c['name'] == 'Germany' }
          france = countries.find { |c| c['name'] == 'France' }

          # Germany span: 10:30 - 10:00 = 30 min = 1800 seconds
          # France span: 11:30 - 11:00 = 30 min = 1800 seconds
          # Total spans = 3600 seconds
          # Each country gets 50% of 1440 = 720 minutes
          expect(germany['minutes']).to eq(720)
          expect(france['minutes']).to eq(720)
          # Total = 1440 (exactly one day)
          expect(germany['minutes'] + france['minutes']).to eq(1440)
        end
      end

      context 'when visiting multiple countries on same day' do
        it 'calculates proportional time and never exceeds one day total' do
          # This tests the fix for the original bug: border crossing should not count double
          # France: 8am-9am (1 hour span = 3600 seconds)
          # Germany: 10am-11am (1 hour span = 3600 seconds)
          jan_1_8am = Time.zone.local(2024, 1, 1, 8, 0, 0).to_i
          jan_1_9am = Time.zone.local(2024, 1, 1, 9, 0, 0).to_i
          jan_1_10am = Time.zone.local(2024, 1, 1, 10, 0, 0).to_i # Border crossing
          jan_1_11am = Time.zone.local(2024, 1, 1, 11, 0, 0).to_i

          create(:point, user: user, timestamp: jan_1_8am, country_name: 'France')
          create(:point, user: user, timestamp: jan_1_9am, country_name: 'France')
          create(:point, user: user, timestamp: jan_1_10am, country_name: 'Germany')
          create(:point, user: user, timestamp: jan_1_11am, country_name: 'Germany')

          digest = calculate_digest
          countries = digest.time_spent_by_location['countries']

          france = countries.find { |c| c['name'] == 'France' }
          germany = countries.find { |c| c['name'] == 'Germany' }

          # France span: 3600 seconds, Germany span: 3600 seconds
          # Total spans: 7200 seconds
          # Each gets 50% of 1440 = 720 minutes
          expect(france['minutes']).to eq(720)
          expect(germany['minutes']).to eq(720)
          # Total = 1440 (exactly one day) - NOT 2 days as the bug would have caused
          expect(france['minutes'] + germany['minutes']).to eq(1440)
        end
      end

      context 'when digest already exists' do
        let!(:existing_digest) do
          create(:users_digest, user: user, year: 2024, period_type: :yearly, distance: 10_000)
        end

        it 'updates the existing digest' do
          expect { calculate_digest }.not_to(change { Users::Digest.count })
        end

        it 'updates the distance' do
          calculate_digest
          expect(existing_digest.reload.distance).to eq(125_000)
        end
      end

      context 'when concurrent calculations keep colliding' do
        it 'retries until the collision clears' do
          attempts = 0
          allow_any_instance_of(Users::Digest).to receive(:save!).and_wrap_original do |original, *args|
            attempts += 1
            raise ActiveRecord::RecordNotUnique, 'duplicate key' if attempts < 3

            original.call(*args)
          end

          expect(calculate_digest).to be_persisted
        end

        it 'gives up after repeated collisions' do
          allow_any_instance_of(Users::Digest).to receive(:save!)
            .and_raise(ActiveRecord::RecordNotUnique, 'duplicate key')

          expect { calculate_digest }.to raise_error(ActiveRecord::RecordNotUnique)
        end
      end
    end

    context 'with previous year data for comparison' do
      let!(:previous_year_stat) do
        create(:stat, user: user, year: 2023, month: 1, distance: 100_000, toponyms: [
                 { 'country' => 'Germany', 'cities' => [{ 'city' => 'Berlin' }] }
               ])
      end

      let!(:current_year_stat) do
        create(:stat, user: user, year: 2024, month: 1, distance: 150_000, toponyms: [
                 { 'country' => 'Germany', 'cities' => [{ 'city' => 'Berlin' }] },
                 { 'country' => 'France', 'cities' => [{ 'city' => 'Paris' }] }
               ])
      end

      it 'calculates year over year comparison' do
        expect(calculate_digest.year_over_year['previous_year']).to eq(2023)
        expect(calculate_digest.year_over_year['distance_change_percent']).to eq(50)
      end

      it 'identifies first time visits' do
        expect(calculate_digest.first_time_visits['countries']).to eq(['France'])
        expect(calculate_digest.first_time_visits['cities']).to eq(['Paris'])
      end
    end

    context 'when user not found' do
      it 'raises ActiveRecord::RecordNotFound' do
        expect do
          described_class.new(999_999, year).call
        end.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context 'when the user is on the Lite cloud plan' do
      let(:user) { create(:user, :lite_plan) }
      let(:year) { Time.current.year }

      before do
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      end

      let!(:in_window_stat) do
        create(:stat, user: user, year: year, month: Time.current.month, distance: 5_000)
      end

      let!(:older_than_window_stat) do
        create(:stat, user: user, year: year - 2, month: 1, distance: 999_999)
      end

      it 'reflects only scoped (12-month window) totals in all_time_stats.total_distance' do
        digest = described_class.new(user.id, year).call

        expect(digest.all_time_stats['total_distance']).to eq('5000')
      end
    end

    context 'when a Lite user requests a boundary year straddling the 12-month window' do
      include ActiveSupport::Testing::TimeHelpers

      let(:user) { create(:user, :lite_plan) }
      let(:year) { 2025 }

      around { |example| travel_to(Time.utc(2026, 9, 6, 12)) { example.run } }

      before do
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)

        create(:stat, user: user, year: year, month: 1, distance: 1_000, toponyms: [
                 { 'country' => 'France', 'cities' => [{ 'city' => 'Paris', 'stayed_for' => 1440 }] }
               ])
        create(:stat, user: user, year: year, month: 3, distance: 1_000, toponyms: [
                 { 'country' => 'France', 'cities' => [{ 'city' => 'Lyon', 'stayed_for' => 1440 }] }
               ])
        create(:stat, user: user, year: year, month: 12, distance: 1_000, toponyms: [
                 { 'country' => 'Russia', 'cities' => [{ 'city' => 'Moscow', 'stayed_for' => 1440 }] }
               ])

        # Raw points: two out-of-window (Jan, France) and two in-window (Dec, Russia)
        create(:point, user: user, timestamp: Time.utc(2025, 1, 1, 10, 0).to_i,
                        country_name: 'France', city: 'Paris')
        create(:point, user: user, timestamp: Time.utc(2025, 1, 2, 10, 0).to_i,
                        country_name: 'France', city: 'Paris')
        create(:point, user: user, timestamp: Time.utc(2025, 12, 1, 10, 0).to_i,
                        country_name: 'Russia', city: 'Moscow')
        create(:point, user: user, timestamp: Time.utc(2025, 12, 2, 10, 0).to_i,
                        country_name: 'Russia', city: 'Moscow')
      end

      it 'excludes older transport and skips a comparison with an inaccessible previous year' do
        create(:stat, user:, year: 2024, month: 12, distance: 1_000)
        january = create(:track, user:, start_at: Time.utc(2025, 1, 1, 10))
        december = create(:track, user:, start_at: Time.utc(2025, 12, 1, 10))
        create(:track_segment, track: january, transportation_mode: :driving, duration: 3600)
        create(:track_segment, track: december, transportation_mode: :walking, duration: 1800)

        digest = described_class.new(user.id, year).call

        expect(digest.activity_breakdown.keys).to eq(['walking'])
        expect(digest.transport_shares).to eq([['walking', 100]])
        expect(digest.year_over_year).to be_empty
      end

      it 'keeps first visits inside the same window as the annual totals' do
        digest = described_class.new(user.id, year).call

        expect(digest.first_time_countries).to eq(['Russia'])
        expect(digest.first_time_cities).to eq(['Moscow'])
      end

      it 'scopes time_spent_by_location countries to the in-window subset' do
        digest = described_class.new(user.id, year).call

        countries = digest.time_spent_by_location['countries'].map { |c| c['name'] }

        expect(countries).to contain_exactly('Russia')
        expect(countries).not_to include('France')
      end

      it 'keeps time_spent_by_location countries consistent with toponyms' do
        digest = described_class.new(user.id, year).call

        toponym_countries = digest.toponyms.map { |t| t['country'] }
        time_spent_countries = digest.time_spent_by_location['countries'].map { |c| c['name'] }

        expect(toponym_countries).to contain_exactly('Russia')
        expect(time_spent_countries).to all(be_in(toponym_countries))
      end

      it 'keeps seasonality consistent with the scoped monthly_distances' do
        digest = described_class.new(user.id, year).call

        # March (France, out of window) must be 0; spring (Mar-May) must be 0
        expect(digest.monthly_distances['3']).to eq('0')
        expect(digest.travel_patterns['seasonality']['spring']).to eq(0)
      end
    end
  end
end
