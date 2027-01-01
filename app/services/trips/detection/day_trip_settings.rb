# frozen_string_literal: true

module Trips
  module Detection
    # Keep the optional rules together in the user's JSON settings. An explicit
    # empty list opts out of the default exclusion of visits to Work.
    class DayTripSettings
      KEY = 'day_trips'
      DISTANCE_KM = (1..1000)
      HOURS = (1..23)

      def initialize(user)
        @user = user
        @values = user.settings_hash[KEY]
        @values = {} unless @values.is_a?(Hash)
      end

      def enabled?
        values['enabled'] == true
      end

      def distance_km
        number(values['distance_km'], DISTANCE_KM) || 30
      end

      def hours
        number(values['hours'], HOURS) || 4
      end

      def excluded_tag_ids
        return [Tag.work_tag(user)&.id].compact unless values['excluded_tag_ids'].is_a?(Array)

        values['excluded_tag_ids'].grep(Integer).uniq.sort
      end

      def changes(input)
        current = { 'enabled' => enabled?, 'distance_km' => distance_km, 'hours' => hours,
                    'excluded_tag_ids' => excluded_tag_ids }
        updated = current.dup
        toggle = input['enabled'].to_s
        updated['enabled'] = toggle == '1' if %w[0 1].include?(toggle)
        updated['distance_km'] = number(input['distance_km'], DISTANCE_KM) || distance_km
        updated['hours'] = number(input['hours'], HOURS) || hours
        if input.key?('excluded_tag_ids')
          ids = input['excluded_tag_ids'].select { |id| id.to_s.match?(/\A[0-9]+\z/) }
          updated['excluded_tag_ids'] = user.tags.where(id: ids).order(:id).ids
        end
        updated unless updated == current
      end

      private

      attr_reader :user, :values

      def number(value, range)
        value.to_i.presence_in(range) if value.to_s.match?(/\A\d+\z/)
      end
    end
  end
end
