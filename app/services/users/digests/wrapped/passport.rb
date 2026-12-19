# frozen_string_literal: true

module Users
  module Digests
    module Wrapped
      # Everything the passport pages show, already cut to what the viewer may see:
      # the owner sees all of it, a public visitor only the sections the owner switched on.
      class Passport
        SHAPES = %w[box round oval double].freeze
        MINUTES_PER_DAY = 1440
        CITIES_PER_STAMP = 3
        STAMPS_PER_PAGE = 6

        attr_reader :digest, :distance_unit

        def initialize(digest, distance_unit:, visibility: nil)
          @public_visibility = visibility&.to_h&.stringify_keys
          @digest = digest
          @distance_unit = distance_unit
          @shown = @public_visibility || Scenes::EVERYTHING_VISIBLE
        end

        def shown?(key)
          @shown[key.to_s] == true
        end

        delegate :year, to: :digest

        def distance
          format_distance(digest.distance) if shown?(:distance)
        end

        def distance_comparison
          digest.distance_comparison_text if shown?(:distance)
        end

        def countries_count
          return unless shown?(:counts)

          digest.wrapped_countries_count
        end

        def cities_count
          digest.cities_count if shown?(:counts)
        end

        def new_countries_count
          digest.first_time_countries.size if shown?(:counts)
        end

        def map?
          shown?(:map) && digest.visited_country_codes.any?
        end

        # Cities the owner chose to show; on the stamps when the map is public, listed on their own otherwise.
        def loose_cities
          return [] if shown?(:map) || !shown?(:city_names)

          digest.wrapped_stamp_entries.flat_map { |entry| stamp_cities(entry) }.uniq
        end

        def visited_codes
          digest.visited_country_codes.to_set
        end

        # First entries are part of the counts, so they hide with them.
        def first_time_names
          @first_time_names ||= shown?(:counts) ? digest.first_time_countries.to_set : Set.new
        end

        def first_time_codes
          return Set.new if first_time_names.empty?

          Country.where(name: first_time_names.to_a).pluck(:iso_a2).to_set & visited_codes
        end

        # Country names only leave the instance where the map already reveals them.
        def stamps
          return [] unless shown?(:map)

          digest.wrapped_stamp_entries.map do |entry|
            stamp(entry, first_time_names.include?(entry['country']))
          end
        end

        def months
          return [] unless shown?(:monthly)

          rows = digest.daily_distances.select { |month, _| (1..12).cover?(month.to_i) }
          peak = rows.map { |_, meters| meters.to_i }.max.to_i
          rows.map do |month, meters|
            # A month that rounds to zero gets no bar; any other month gets at least a visible one.
            moved = ::Users::Digest.convert_distance(meters.to_i, distance_unit).round.positive?
            { name: I18n.t('date.month_names')[month.to_i], distance: (format_distance(meters) if shown?(:distance)),
              ratio: moved && peak.positive? ? meters.to_f / peak : 0, peak: peak.positive? && meters.to_i == peak }
          end
        end

        def busiest_month
          return if !shown?(:monthly) && digest.pre_wrapped_link?

          month, meters = digest.daily_distances.max_by { |_month, value| value.to_i }
          return unless meters.to_i.positive?

          { name: I18n.t('date.month_names')[month.to_i] }
        end

        def transport
          return [] unless shown?(:transport)

          digest.transport_shares(limit: 4).map do |mode, percentage|
            { name: ::Users::Digest.transport_mode_name(mode), percentage: percentage }
          end
        end

        def year_over_year
          change = digest.yoy_distance_change
          return if !shown?(:year_over_year) || digest.previous_year.nil? || change.nil?

          { year: digest.previous_year, change: signed(change),
            countries: (signed(digest.yoy_countries_change) if shown?(:counts) && digest.yoy_countries_change),
            cities: (signed(digest.yoy_cities_change) if shown?(:counts) && digest.yoy_cities_change) }
        end

        def spreads(include_summary:)
          pairs = pages(include_summary:).each_slice(2).to_a
          awards = Awards.new(digest.user, year, visibility: @public_visibility).call if shown?(:achievements)
          pairs << [[:featured, awards[:featured]], [:awards, awards]] if awards
          pairs
        end

        # A missing map leaves one summary page in the ordinary reading order.
        def pages(include_summary:)
          leaves = include_summary ? [[:summary]] : []
          stamps.each_slice(STAMPS_PER_PAGE) do |batch|
            leaves << [:stamps, batch]
            leaves << [:entries, batch] if batch.any? { |stamp| stamp[:cities].any? || stamp[:days] }
          end
          loose_cities.each_slice(STAMPS_PER_PAGE * CITIES_PER_STAMP) { |cities| leaves << [:cities, cities] }

          # Give the chart its own leaf when the rest of the log can face it.
          chart = months
          if leaves.size.even? && chart.any? && (transport.any? || year_over_year)
            leaves << [:months, chart]
            chart = []
          end
          leaves << [:log, chart] if chart.any? || busiest_month || transport.any? || year_over_year
          leaves
        end

        # Two machine-readable lines in the ICAO TD3 shape: 44 characters each.
        def mrz
          first = "P<DAW#{year}<<#{mrz_token(I18n.t('wrapped.passport.mrz_name'))}"
          parts = []
          parts << "#{digest.distance.to_i / 1000}KM" if shown?(:distance)
          parts << "#{countries_count}C<#{cities_count}T" if shown?(:counts)
          [first, "#{year}#{parts.join('<<')}"].map { |line| line.ljust(44, '<')[0, 44] }
        end

        private

        def stamp(entry, first_visit)
          name = entry['country']
          seed = Zlib.crc32(name)
          {
            country: name,
            date: (entry_date(name) if shown?(:dates)),
            cities: shown?(:city_names) ? stamp_cities(entry) : [],
            days: (days_in(name) if shown?(:time_by_country)),
            first: first_visit,
            ink: first_visit ? 'red' : 'blue',
            shape: SHAPES[seed % SHAPES.size],
            tilt: ((seed * 7) % 15) - 7
          }
        end

        def entry_date(name)
          value = digest.travel_patterns.to_h.dig('first_entry_dates', name)
          return if value.blank?

          date = Date.iso8601(value)
          return unless date.year == year

          @earliest_day ||= digest.user.data_window_start&.in_time_zone(digest.user.timezone_iana)&.to_date ||
                            Date.new(year, 1, 1)
          date if date >= @earliest_day
        rescue Date::Error
          nil
        end

        def stamp_cities(entry)
          Array(entry['cities']).pluck('city').compact_blank.first(CITIES_PER_STAMP)
        end

        def days_in(country)
          minutes = digest.top_countries_by_time.find { |row| row['name'] == country }&.dig('minutes').to_i
          (minutes.to_f / MINUTES_PER_DAY).round if minutes.positive?
        end

        def mrz_token(text)
          I18n.transliterate(text.to_s).upcase.gsub(/[^A-Z0-9]+/, '<')
        end

        def format_distance(meters)
          value = ::Users::Digest.convert_distance(meters.to_i, distance_unit).round
          I18n.t(distance_unit == 'mi' ? 'units.miles' : 'units.kilometers',
                 value: ActiveSupport::NumberHelper.number_to_delimited(value))
        end

        def signed(number)
          rounded = number.to_f.round
          rounded.zero? ? '0' : format('%+d', rounded)
        end
      end
    end
  end
end
