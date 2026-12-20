# frozen_string_literal: true

class Tracks::BackfillScheduler
  DEBOUNCE_DELAY = 1.minute
  REDIS_KEY_TTL = 6.hours

  POP_RANGE_SCRIPT = <<~LUA
    local bounds = redis.call('ZRANGE', KEYS[1], 0, -1)
    local ids = redis.call('SMEMBERS', KEYS[3])
    redis.call('DEL', KEYS[1], KEYS[2], KEYS[3])
    return {bounds, ids}
  LUA

  def initialize(user_id, timestamps)
    @user_id = user_id
    @timestamps = timestamps.compact
  end

  def call(incoming_ids: [])
    return if @timestamps.empty?

    earliest = @timestamps.min
    return if earliest >= realtime_window_start

    redis_pool.with do |redis|
      latest = @timestamps.max
      scheduled = redis.multi do |batch|
        batch.set(schedule_key, 1, nx: true, ex: REDIS_KEY_TTL.to_i)
        batch.expire(schedule_key, REDIS_KEY_TTL.to_i)
        batch.zadd(range_key, earliest, earliest.to_s, latest, latest.to_s)
        batch.expire(range_key, REDIS_KEY_TTL.to_i)
        incoming_ids.each_slice(1000) { |ids| batch.sadd(arrivals_key, *ids) }
        batch.expire(arrivals_key, REDIS_KEY_TTL.to_i)
      end.first
      Tracks::BackfillGenerationJob.set(wait: DEBOUNCE_DELAY).perform_later(@user_id) if scheduled
    end
  end

  def self.pop_range(user_id, &)
    new(user_id, []).pop_range(&)
  end

  def pop_range
    redis_pool.with do |redis|
      bounds, ids = redis.call('EVAL', POP_RANGE_SCRIPT, 3, range_key, schedule_key, arrivals_key)
      return nil if bounds.blank?

      yield ids.map!(&:to_i) if block_given?
      [bounds.first.to_i, bounds.last.to_i]
    end
  end

  private

  def realtime_window_start
    Tracks::IncrementalGenerator::LOOKBACK_HOURS.hours.ago.to_i
  end

  def arrivals_key
    "#{range_key}:arrivals"
  end

  def range_key
    "track_backfill_range:user:#{@user_id}"
  end

  def schedule_key
    "track_backfill:user:#{@user_id}"
  end

  def redis_pool
    Sidekiq.redis_pool
  end
end
