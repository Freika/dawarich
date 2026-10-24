# frozen_string_literal: true

module Users
  module Digests
    class CalculateYear
      MINUTES_PER_DAY = 1440

      def initialize(user_id, year)
        @user = ::User.find(user_id)
        @year = year.to_i
      end

      def call
        Time.use_zone(user.timezone_iana) { calculate }
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        @attempts = @attempts.to_i + 1
        raise if @attempts >= 3

        retry
      end

      private

      attr_reader :user, :year

      def calculate
        return nil if monthly_stats.empty?

        digest = find_or_build_digest

        digest.assign_attributes(
          distance: total_distance,
          toponyms: aggregate_toponyms,
          monthly_distances: build_monthly_distances,
          time_spent_by_location: calculate_time_spent,
          first_time_visits: calculate_first_time_visits,
          year_over_year: calculate_yoy_comparison,
          all_time_stats: calculate_all_time_stats,
          travel_patterns: calculate_travel_patterns,
          flight_distance: monthly_stats.sum(:flight_distance)
        )

        digest.save!
        digest
      end

      def find_or_build_digest
        existing = user.digests.yearly.where(year: year).order(:id).to_a
        existing.drop(1).each(&:destroy)

        existing.first || user.digests.yearly.new(year: year)
      end

      def monthly_stats
        @monthly_stats ||= user.scoped_stats.where(year: year).order(:month)
      end

      def total_distance
        monthly_stats.sum(:distance)
      end

      def aggregate_toponyms
        country_cities = Hash.new { |h, k| h[k] = Set.new }

        monthly_stats.each do |stat|
          toponyms = stat.toponyms
          next unless toponyms.is_a?(Array)

          toponyms.each do |toponym|
            next unless toponym.is_a?(Hash)

            country = toponym['country']
            next if country.blank?

            cities = country_cities[country]
            next unless toponym['cities'].is_a?(Array)

            toponym['cities'].each do |city|
              city_name = city['city'] if city.is_a?(Hash)
              cities.add(city_name) if city_name.present?
            end
          end
        end

        country_cities.sort_by { |country, cities| [-cities.size, country] }.map do |country, cities|
          {
            'country' => country,
            'cities' => cities.to_a.sort.map { |city| { 'city' => city } }
          }
        end
      end

      def build_monthly_distances
        result = {}

        monthly_stats.each do |stat|
          result[stat.month.to_s] = stat.distance.to_s
        end

        # Fill in missing months with 0
        (1..12).each do |month|
          result[month.to_s] ||= '0'
        end

        result
      end

      def calculate_time_spent
        country_minutes = calculate_actual_country_minutes

        {
          'countries' => format_top_countries(country_minutes),
          'cities' => calculate_city_time_spent,
          'total_country_minutes' => country_minutes.values.sum
        }
      end

      def format_top_countries(country_minutes)
        country_minutes
          .sort_by { |name, minutes| [-minutes, name] }
          .first(10)
          .map { |name, minutes| { 'name' => name, 'minutes' => minutes } }
      end

      def calculate_actual_country_minutes
        # Use SQL aggregation to avoid loading millions of points into memory
        # Groups by date and country, returning min/max timestamps and country count per day
        daily_country_stats = fetch_daily_country_stats
        country_minutes = Hash.new(0)

        # Group by date to process multi-country days
        daily_country_stats.group_by { |row| row['point_date'] }.each_value do |day_rows|
          if day_rows.size == 1
            # Single country day - assign full day
            country_minutes[day_rows.first['country_name']] += MINUTES_PER_DAY
          else
            # Multi-country day - calculate proportional time
            calculate_proportional_time_from_stats(day_rows, country_minutes)
          end
        end

        country_minutes
      end

      def year_bounds
        start_of_year = ActiveSupport::TimeZone[user.timezone_iana].local(year, 1, 1, 0, 0, 0)
        lower_bound = [start_of_year, user.data_window_start].compact.max.to_i

        [lower_bound, start_of_year.end_of_year.to_i]
      end

      def calculate_visited_country_codes
        lower_bound, upper_bound = year_bounds

        user.points.not_flyover.not_anomaly.where(timestamp: lower_bound..upper_bound).joins(:country)
            .where.not(countries: { iso_a2: Wrapped::WorldMap::UNKNOWN_ISO_A2 })
            .distinct.order('countries.iso_a2').pluck('countries.iso_a2')
      end

      def fetch_daily_country_stats
        timezone = user.timezone_iana
        lower_bound, upper_bound = year_bounds
        country = Countries::NameAliases::POINT_NAME_SQL

        sql = <<~SQL
          SELECT
            DATE(to_timestamp(points.timestamp) AT TIME ZONE #{ActiveRecord::Base.connection.quote(timezone)}) as point_date,
            #{country} as country_name,
            MIN(points.timestamp) as min_timestamp,
            MAX(points.timestamp) as max_timestamp
          FROM points
          #{Countries::NameAliases.point_joins_sql}
          WHERE points.user_id = #{user.id}
            AND points.timestamp >= #{lower_bound}
            AND points.timestamp <= #{upper_bound}
            AND points.country_name IS NOT NULL
            AND points.country_name != ''
            AND points.anomaly IS NOT TRUE
            AND #{CountriesAndCities.not_flyover_sql('points.velocity')}
          GROUP BY point_date, #{country}
          ORDER BY point_date, min_timestamp, #{country} COLLATE "C"
        SQL

        ActiveRecord::Base.connection.execute(sql).to_a
      end

      def calculate_proportional_time_from_stats(day_rows, country_minutes)
        country_spans = {}

        day_rows.each do |row|
          span_seconds = row['max_timestamp'].to_i - row['min_timestamp'].to_i
          # Minimum 60 seconds (1 min) for single-point countries
          country_spans[row['country_name']] = [span_seconds, 60].max
        end

        total_spans = country_spans.values.sum.to_f

        country_spans.each do |country, span|
          proportional_minutes = (span / total_spans * MINUTES_PER_DAY).round
          country_minutes[country] += proportional_minutes
        end
      end

      def calculate_city_time_spent
        city_time = aggregate_city_time_from_monthly_stats

        city_time
          .sort_by { |_, minutes| -minutes }
          .first(10)
          .map { |name, minutes| { 'name' => name, 'minutes' => minutes } }
      end

      def aggregate_city_time_from_monthly_stats
        city_time = Hash.new(0)

        monthly_stats.each do |stat|
          process_stat_toponyms(stat, city_time)
        end

        city_time
      end

      def process_stat_toponyms(stat, city_time)
        toponyms = stat.toponyms
        return unless toponyms.is_a?(Array)

        toponyms.each do |toponym|
          process_toponym_cities(toponym, city_time)
        end
      end

      def process_toponym_cities(toponym, city_time)
        return unless toponym.is_a?(Hash)
        return unless toponym['cities'].is_a?(Array)

        toponym['cities'].each do |city|
          next unless city.is_a?(Hash)

          stayed_for = city['stayed_for'].to_i
          city_name = city['city']

          city_time[city_name] += stayed_for if city_name.present?
        end
      end

      def calculate_first_time_visits
        FirstTimeVisitsCalculator.new(user, year).call
      end

      def calculate_yoy_comparison
        YearOverYearCalculator.new(user, year).call
      end

      def calculate_all_time_stats
        {
          'total_countries' => user.countries_visited_uncached.size,
          'total_cities' => user.cities_visited_uncached.size,
          'total_distance' => user.scoped_stats.sum(:distance).to_s
        }
      end

      def calculate_travel_patterns
        {
          'time_of_day' => Stats::TimeOfDayQuery.new(user, year, nil, user.timezone).call,
          'seasonality' => SeasonalityCalculator.new(user, year).call,
          'activity_breakdown' => ActivityBreakdownCalculator.new(user, year, nil).call,
          'visited_country_codes' => calculate_visited_country_codes
        }
      end
    end
  end
end
