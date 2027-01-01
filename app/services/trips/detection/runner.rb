# frozen_string_literal: true

module Trips
  module Detection
    # One Trip Detection run for one user: reads the visible history, turns it
    # into trip periods and reconciles the user's Detected Trips with them.
    class Runner
      LONG_ABSENCE_KEY = 'trip_detection_long_absence'

      def initialize(user)
        @user = user
      end

      # Returns the trips this run created.
      def call
        has_home = user.homes.exists?
        runs = has_home ? AwayPeriods.new(user).call : []
        result = Candidates.new(runs, time_zone: Time.find_zone!(user.timezone_iana),
                                      max_days: user.safe_settings.trip_detection_max_days).call
        periods = result.periods
        rules = DayTripSettings.new(user)
        periods = with_day_trips(periods, rules, runs) if has_home && rules.enabled?
        record_long_absence(result.long_absence)
        return [] unless user_at_scanned_settings.exists?

        I18n.with_locale(user.locale) { Reconciler.new(user, periods).call }
      end

      private

      attr_reader :user

      def with_day_trips(overnight, rules, runs)
        distance = rules.distance_km * 1000
        runs = AwayPeriods.new(user, away_distance_m: distance).call unless distance == Policy::AWAY_DISTANCE_M
        (overnight + DayTrips.new(user, rules).call(runs, overnight:)).sort_by(&:started_at)
      end

      def user_at_scanned_settings
        limit = user.settings_hash['trip_detection_max_days']&.to_s
        snapshot = user.settings_hash.slice(DayTripSettings::KEY)
        User.where(id: user.id)
            .where("settings -> 'day_trips' IS NOT DISTINCT FROM (?::jsonb -> 'day_trips')", snapshot.to_json)
            .where("settings ->> 'trip_detection_max_days' IS NOT DISTINCT FROM ?", limit)
      end

      # One statement on this key only, and only when the value changes, so a
      # settings save running at the same time keeps everything else it wrote.
      def record_long_absence(flag)
        stored = "COALESCE(settings -> '#{LONG_ABSENCE_KEY}' = 'true'::jsonb, FALSE)"
        object = "CASE WHEN jsonb_typeof(settings) = 'object' THEN settings ELSE '{}'::jsonb END"

        user_at_scanned_settings.where("#{stored} <> ?", flag).update_all(
          ActiveRecord::Base.sanitize_sql_array(
            ["settings = jsonb_set(#{object}, '{#{LONG_ABSENCE_KEY}}', to_jsonb(?::boolean)), updated_at = ?",
             flag, Time.current]
          )
        )
      end
    end
  end
end
