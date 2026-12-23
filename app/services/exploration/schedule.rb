# frozen_string_literal: true

module Exploration
  class Schedule
    # Hexagonal fog uses the same snapshot independently of achievements.
    def self.background_refresh?(user)
      return true if user.feature_enabled?(:achievements)

      settings = user.safe_settings
      settings.fog_of_war_mode == 'hexagons' && settings.enabled_map_layers.include?('Fog of War')
    end

    def self.call(user)
      state = State.find_or_create_by!(user_id: user.id)
      state.update_column(:activated_at, Time.current) unless state.activated_at
      return state if state.settled?(Snapshot.find_by(id: state.snapshot_id))

      now = Time.current
      claimed = State.where(id: state.id).where('requested_at IS NULL OR requested_at < ?', 1.hour.ago)
                     .update_all(requested_at: now)
      return state.reload unless claimed.positive?

      begin
        if background_refresh?(user)
          RebuildJob.perform_later(user.id)
        else
          RebuildJob.perform_later(user.id, on_demand: true)
        end
      rescue StandardError => e
        State.where(id: state.id, requested_at: now).update_all(requested_at: nil, failed_at: Time.current)
        Rails.logger.error("Exploration enqueue failed: #{e.class}")
      end
      state.reload
    end
  end
end
