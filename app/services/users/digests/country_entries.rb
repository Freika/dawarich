# frozen_string_literal: true

module Users
  module Digests
    # The first eligible observation in the digest year, including name-only imports.
    class CountryEntries
      def initialize(user, year)
        @user = user
        @zone = ActiveSupport::TimeZone[user.timezone_iana]
        start = @zone.local(year, 1, 1)
        @range = [start, user.data_window_start].compact.max.to_i..start.end_of_year.to_i
      end

      def codes
        rows.filter_map { |(code, _name), _| code }.uniq.sort - [Wrapped::WorldMap::UNKNOWN_ISO_A2]
      end

      def dates
        rows.sort_by(&:last).each_with_object({}) do |((_code, name), timestamp), dates|
          dates[name] ||= Time.at(timestamp).in_time_zone(@zone).to_date.iso8601 if name.present?
        end
      end

      private

      def rows
        @rows ||= @user.points.not_flyover.not_anomaly.where(timestamp: @range)
                       .joins(Countries::NameAliases.point_joins_sql)
                       .group('countries.iso_a2', Arel.sql(Countries::NameAliases::POINT_NAME_SQL))
                       .minimum(:timestamp)
      end
    end
  end
end
