# frozen_string_literal: true

module Achievements
  class CheckJob < ApplicationJob
    queue_as :achievements

    # A dwell query past PlannedRows::STATEMENT_TIMEOUT would time out again on retry.
    # Pending timestamps stay queued for the next scheduled check.
    discard_on ActiveRecord::QueryCanceled do |job, error|
      Rails.logger.warn("Achievements::CheckJob discarded for user #{job.arguments.first}: #{error.class}")
    end

    DEBOUNCE_DELAY = 1.minute
    LOCK_TTL = 1.hour
    PENDING_TTL = 3.days

    def self.schedule(user_id, oldest_timestamp: nil)
      return unless User.with_feature(:achievements).exists?(user_id)

      oldest_timestamp = yield if block_given?
      remember(user_id, oldest_timestamp) if oldest_timestamp
      newly_scheduled = Sidekiq.redis { |redis| redis.set(lock_key(user_id), 1, nx: true, ex: LOCK_TTL.to_i) }

      set(wait: DEBOUNCE_DELAY).perform_later(user_id) if newly_scheduled
    end

    def self.defer(user_id, oldest_timestamp:)
      return unless oldest_timestamp && User.with_feature(:achievements).exists?(user_id)

      remember(user_id, oldest_timestamp)
    end

    def self.remember(user_id, oldest_timestamp)
      Sidekiq.redis do |redis|
        redis.zadd(pending_key(user_id), oldest_timestamp.to_i, "#{oldest_timestamp.to_i}:#{SecureRandom.hex(4)}")
        redis.expire(pending_key(user_id), PENDING_TTL.to_i)
      end
    end
    private_class_method :remember

    def self.pending_members(user_id)
      Sidekiq.redis { |redis| redis.zrange(pending_key(user_id), 0, -1) }
    end

    def self.pending_timestamps(user_id)
      pending_members(user_id).map(&:to_i)
    end

    def self.lock_key(user_id)
      "achievements_check:user:#{user_id}"
    end

    def self.pending_key(user_id)
      "achievements_check:user:#{user_id}:oldest"
    end

    # Older queued jobs still send force:, which no longer changes behavior.
    # revoke: award keys to take back, for when a set gained regions; the check
    # awards them again only to users who completed the new set.
    def perform(user_id, notify: true, oldest_timestamp: nil, force: false, revoke: []) # rubocop:disable Lint/UnusedMethodArgument
      Sidekiq.redis { |redis| redis.del(self.class.lock_key(user_id)) }
      user = User.find_by(id: user_id)
      return unless user

      unless user.feature_enabled?(:achievements)
        Sidekiq.redis { |redis| redis.del(self.class.pending_key(user_id)) }
        return
      end

      pending = self.class.pending_members(user_id)
      notify &&= Progress.current_exploration.exists?(user_id: user_id)
      oldest_timestamp = [oldest_timestamp, *pending.map(&:to_i)].compact.min
      checker = Achievements::RegionSetChecker.new(user, notify:, oldest_timestamp:, **({ revoke: } if revoke.any?))
      result = checker.call
      Achievements::CollectionSchedule.call(user, notify: notify)

      # Keep pending edits for the next check if the geographic calculation had to wait.
      return if result == :boundaries_pending

      Sidekiq.redis { |redis| redis.zrem(self.class.pending_key(user_id), pending) } if pending.any?
    end
  end
end
