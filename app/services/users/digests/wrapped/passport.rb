# frozen_string_literal: true

module Users
  module Digests
    module Wrapped
      # Everything the passport pages show, already cut to what the viewer may see:
      # the owner sees all of it, a public visitor only the sections the owner switched on.
      class Passport
        INKS = %w[red blue green violet].freeze
        SHAPES = %w[box round oval double].freeze
        MINUTES_PER_DAY = 1440
        CITIES_PER_STAMP = 3

        attr_reader :digest, :distance_unit

        def initialize(digest, distance_unit:, visibility: nil)
          @digest = digest
          @distance_unit = distance_unit
          @shown = (visibility || Scenes::EVERYTHING_VISIBLE).to_h.stringify_keys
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

          geocoded = digest.countries_count
          geocoded.positive? ? geocoded : digest.visited_country_codes.size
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

          Array(digest.toponyms).flat_map { |entry| Array(entry['cities']).pluck('city') }.compact_blank.uniq
        end

        def visited_codes
          digest.visited_country_codes.to_set
        end

        # First entries are part of the counts, so they hide with them.
        def first_time_codes
          return Set.new if !shown?(:counts) || digest.first_time_countries.empty?

          Country.where(name: digest.first_time_countries).pluck(:iso_a2).to_set
        end

        # Country names only leave the instance where the map already reveals them.
        def stamps
          return [] unless shown?(:map)

          first = shown?(:counts) ? digest.first_time_countries.to_set : Set.new
          Array(digest.toponyms).select { |entry| entry['country'].present? }.each_with_index.map do |entry, index|
            stamp(entry, first.include?(entry['country']), index)
          end
        end

        def months
          return [] unless shown?(:monthly)

          rows = digest.daily_distances.select { |month, _| (1..12).cover?(month.to_i) }
          peak = rows.map { |_, meters| meters.to_i }.max.to_i
          rows.map do |month, meters|
            # A month that rounds to zero gets no bar; any other month gets at least a visible one.
            moved = ::Users::Digest.convert_distance(meters.to_i, distance_unit).round.positive?
            { name: I18n.t('date.month_names')[month.to_i], distance: format_distance(meters),
              ratio: moved && peak.positive? ? meters.to_f / peak : 0, peak: peak.positive? && meters.to_i == peak }
          end
        end

        def busiest_month
          month, meters = digest.daily_distances.max_by { |_month, value| value.to_i }
          return unless meters.to_i.positive?

          { name: I18n.t('date.month_names')[month.to_i], distance: (format_distance(meters) if shown?(:distance)) }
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

        def log?
          months.any? || busiest_month || transport.any? || year_over_year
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

        def stamp(entry, first_visit, index)
          name = entry['country']
          seed = Zlib.crc32(name)
          {
            country: name,
            cities: shown?(:city_names) ? stamp_cities(entry) : [],
            days: (days_in(name) if shown?(:time_by_country)),
            first: first_visit,
            ink: INKS[index % INKS.size],
            shape: SHAPES[(seed / INKS.size) % SHAPES.size],
            tilt: ((seed * 7) % 25) - 12
          }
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
          I18n.t('helpers.users.digests.distance_with_unit',
                 distance: ActiveSupport::NumberHelper.number_to_delimited(value), unit: distance_unit)
        end

        def signed(number)
          rounded = number.to_f.round
          rounded.zero? ? '0' : format('%+d', rounded)
        end
      end
    end
  end
end
