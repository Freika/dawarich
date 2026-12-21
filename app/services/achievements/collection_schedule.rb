# frozen_string_literal: true

module Achievements
  class CollectionSchedule
    def self.call(user, notify: true, throttle: true)
      return unless user&.feature_enabled?(:achievements)

      state = CollectionState.for_user!(user.id)
      return state if throttle ? state.settled? : state.current?

      now = Time.current
      claimed = CollectionState.where(id: state.id).where('requested_at IS NULL OR requested_at < ?', 1.hour.ago)
                               .update_all(requested_at: now)
      return state.reload unless claimed.positive?

      CollectionCheckJob.perform_later(user.id, notify: notify)
      state.reload
    rescue StandardError => e
      CollectionState.where(id: state&.id, requested_at: now).update_all(requested_at: nil, failed_at: Time.current)
      reason = e.message.lines.first.to_s.strip.truncate(200)
      Rails.logger.error("Achievement collection enqueue failed for user_id=#{user&.id}: #{e.class}: #{reason}")
      state
    end
  end
end
