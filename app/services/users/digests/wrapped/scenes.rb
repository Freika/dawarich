# frozen_string_literal: true

module Users
  module Digests
    module Wrapped
      class Scenes
        TRANSPORT_LIMIT = 3
        SEPARATOR = ' · '
        EVERYTHING_VISIBLE = ::Users::Digest::WRAPPED_VISIBILITY_DEFAULTS.transform_values { true }.freeze

        def initialize(digest, distance_unit:)
          @digest = digest
          @distance_unit = distance_unit
        end

        def eligible?
          digest.distance.positive? && digest.countries_count.positive?
        end

        def all
          build(EVERYTHING_VISIBLE)
        end

        def public(visibility)
          build(visibility.to_h.stringify_keys)
        end

        private

        attr_reader :digest, :distance_unit

        def build(shown)
          [
            (distance_scene if shown['distance']),
            (countries_scene if shown['counts']),
            (cities_scene if shown['counts']),
            busiest_month_scene(with_distance: shown['distance']),
            (transport_scene if shown['transport']),
            (year_over_year_scene if shown['year_over_year']),
            summary_scene(shown)
          ].compact
        end

        def distance_scene
          scene(:distance, value: format_distance(digest.distance), detail: digest.distance_comparison_text)
        end

        def countries_scene
          count = digest.countries_count
          return unless count.positive?

          scene(:countries, value: count.to_s,
                            detail: count_detail(:countries, digest.first_time_countries.size,
                                                 digest.total_countries_all_time))
        end

        def cities_scene
          count = digest.cities_count
          return unless count.positive?

          scene(:cities, value: count.to_s,
                         detail: count_detail(:cities, digest.first_time_cities.size, digest.total_cities_all_time))
        end

        def busiest_month_scene(with_distance:)
          month, meters = digest.daily_distances.max_by { |_month, distance| distance.to_i }
          return unless meters.to_i.positive?

          scene(:busiest_month, value: I18n.t('date.month_names')[month.to_i],
                                detail: with_distance ? format_distance(meters) : '')
        end

        def transport_scene
          top = top_transport_modes
          return if top.empty?

          labels = top.map { |mode, percentage| mode_label(mode, percentage) }
          scene(:transport, value: labels.first, detail: labels.drop(1).join(SEPARATOR))
        end

        def year_over_year_scene
          change = digest.yoy_distance_change
          return if digest.previous_year.nil? || change.nil?

          scene(:year_over_year, value: "#{signed(change)}%", detail: year_over_year_detail,
                                 year: digest.previous_year)
        end

        def year_over_year_detail
          countries = digest.yoy_countries_change
          cities = digest.yoy_cities_change
          return '' if countries.nil? || cities.nil?

          translate('year_over_year.detail', countries: signed(countries), cities: signed(cities))
        end

        def summary_scene(shown)
          parts = []
          parts << format_distance(digest.distance) if shown['distance']
          if shown['counts']
            parts << translate('summary.countries', count: digest.countries_count) if digest.countries_count.positive?
            parts << translate('summary.cities', count: digest.cities_count) if digest.cities_count.positive?
          end

          scene(:summary, value: digest.year.to_s, detail: parts.join(SEPARATOR))
        end

        def scene(key, value:, detail: '', **title_options)
          { key: key, title: translate("#{key}.title", **title_options), value: value, detail: detail }
        end

        def count_detail(kind, newly_visited, all_time)
          return translate("#{kind}.new", count: newly_visited) if newly_visited.positive?
          return translate("#{kind}.all_time", count: all_time) if all_time.positive?

          ''
        end

        def top_transport_modes
          digest.activity_breakdown.except('stationary')
                .filter_map { |mode, stats| [mode, stats['percentage'].to_i] if stats.is_a?(Hash) }
                .select { |_mode, percentage| percentage.positive? }
                .sort_by { |mode, percentage| [-percentage, mode] }
                .first(TRANSPORT_LIMIT)
        end

        def mode_label(mode, percentage)
          name = I18n.t("transportation_modes.#{mode}", default: mode.humanize)
          translate('transport.mode', mode: name, percentage: percentage)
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

        def translate(key, **options)
          I18n.t("wrapped.scenes.#{key}", **options)
        end
      end
    end
  end
end
