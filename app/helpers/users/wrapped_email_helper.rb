# frozen_string_literal: true

module Users
  module WrappedEmailHelper
    FIRST_TIME_LIMIT = 12

    def wrapped_email_time_rows(entries)
      entries.map { |entry| [entry['name'], format_time_spent(entry['minutes'].to_i)] }
    end

    def wrapped_email_first_time(digest)
      { countries: digest.first_time_countries, cities: digest.first_time_cities }
        .reject { |_kind, names| names.empty? }
        .map { |kind, names| wrapped_email_first_time_line(kind, names) }
    end

    def wrapped_email_month_rows(digest, unit)
      meters = (1..12).map { |month| digest.monthly_distances.to_h[month.to_s].to_f }
      peak = meters.max
      return [] unless peak.positive?

      labels = I18n.t('date.abbr_month_names').compact
      meters.each_with_index.map do |value, index|
        percent = value.positive? ? [(value / peak * 100).round, 2].max : 0
        [labels[index], distance_with_unit(value, unit), percent]
      end
    end

    def wrapped_email_year_over_year_rows(digest)
      return [] if digest.yoy_distance_change.nil? || digest.previous_year.blank?

      [
        [t('wrapped.email.numbers.distance'), digest.yoy_distance_change, yoy_change_text(digest.yoy_distance_change)],
        [t('wrapped.email.numbers.countries'), digest.yoy_countries_change, signed_count(digest.yoy_countries_change)],
        [t('wrapped.email.numbers.cities'), digest.yoy_cities_change, signed_count(digest.yoy_cities_change)]
      ].reject { |_label, change, _text| change.nil? }.map { |label, _change, text| [label, text] }
    end

    def wrapped_email_all_time_rows(digest, unit)
      distance = digest.total_distance_all_time
      countries = digest.wrapped_total_countries_all_time
      cities = digest.total_cities_all_time

      [
        [t('wrapped.email.numbers.distance'), distance, distance_with_unit(distance, unit)],
        [t('wrapped.email.numbers.countries'), countries, number_with_delimiter(countries)],
        [t('wrapped.email.numbers.cities'), cities, number_with_delimiter(cities)]
      ].select { |_label, count, _text| count.to_i.positive? }.map { |label, _count, text| [label, text] }
    end

    private

    def signed_count(number)
      number.to_i.zero? ? '0' : format('%+d', number.to_i)
    end

    def wrapped_email_first_time_line(kind, names)
      shown = names.first(FIRST_TIME_LIMIT).join(', ')
      hidden = names.size - FIRST_TIME_LIMIT
      shown = "#{shown} #{t('wrapped.email.first_time.more', count: hidden)}" if hidden.positive?
      [t("wrapped.email.first_time.#{kind}", count: names.size), shown]
    end
  end
end
