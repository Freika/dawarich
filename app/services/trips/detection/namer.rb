# frozen_string_literal: true

module Trips
  module Detection
    # Names a Detected Trip in the current locale: the city with the most days for
    # a one-country trip, up to three countries in order of arrival otherwise,
    # and the date range when neither is known.
    class Namer
      MAX_COUNTRIES = 3

      def initialize(user, started_at:, ended_at:)
        @user = user
        @zone = user.timezone_iana
        @trip = Trip.new(user:, started_at:, ended_at:)
        @start_date = started_at.in_time_zone(@zone).to_date
        @end_date = ended_at.in_time_zone(@zone).to_date
      end

      def call
        visited_countries
        countries = @trip.canonical_visited_countries
        places = countries.size > 1 ? countries.first(MAX_COUNTRIES) : [top_city || countries.first].compact
        return fallback if places.empty?

        I18n.t('trip_detection.name', places: places.join(I18n.t('trip_detection.list_separator')),
                                      month: I18n.l(@start_date, format: I18n.t('trip_detection.formats.month_year')))
      end

      # The trip's countries as Trip#calculate_countries stores them.
      def visited_countries
        @visited_countries ||= @trip.calculate_countries
      end

      def fallback
        I18n.t('trip_detection.fallback_name', range:)
      end

      private

      def range
        return I18n.l(@end_date, format: I18n.t('trip_detection.range.cross_year.end')) if @start_date == @end_date

        span = if @start_date.year != @end_date.year then 'cross_year'
               elsif @start_date.month != @end_date.month then 'same_year'
               else 'same_month'
               end
        I18n.t("trip_detection.range.#{span}.pattern",
               start: I18n.l(@start_date, format: I18n.t("trip_detection.range.#{span}.start")),
               end: I18n.l(@end_date, format: I18n.t("trip_detection.range.#{span}.end")))
      end

      # A trip's bounds reach the points at home, and the way out leads through the home town,
      # so the whole town is left out, not only the points at home. On a short trip the towns
      # passed on the way out and back have as many days as the destination; it has more hours.
      def top_city
        day = "(to_timestamp(points.timestamp) AT TIME ZONE #{Point.connection.quote(@zone)})::date"
        located = @trip.points.not_flyover.where.not(city: [nil, '']).reorder(nil)

        located.where.not(city: home_towns(day)).group(:city)
               .order(Arel.sql("COUNT(DISTINCT #{day}) DESC, COUNT(DISTINCT points.timestamp / 3600) DESC, " \
                               'COUNT(*) DESC, MIN(points.timestamp), points.city'))
               .pick(:city)
      end

      # The cities of the trip's points within the radius of a Home in effect on their local date,
      # as AwayPeriods reads it, and of that Home's place.
      # ponytail: an open start counts from the beginning of time, where AwayPeriods starts it at the
      # first point seen at the Home; the two differ only for points the user never recorded there.
      # ST_Distance, not ST_DWithin: as in AwayPeriods, the spatial index would read every point
      # ever recorded at the Home for each trip.
      def home_towns(day)
        @trip.points.not_flyover.reorder(nil)
             .joins('JOIN homes ON homes.user_id = points.user_id JOIN places ON places.id = homes.place_id')
             .where("homes.started_on IS NULL OR homes.started_on <= #{day}")
             .where("homes.ended_on IS NULL OR homes.ended_on >= #{day}")
             .where('ST_Distance(points.lonlat, places.lonlat::geography) <= GREATEST(places.visit_radius, ?)',
                    Policy::HOME_RADIUS_FLOOR_M)
             .distinct.pluck('points.city', 'places.city').flatten.compact_blank.uniq
      end
    end
  end
end
