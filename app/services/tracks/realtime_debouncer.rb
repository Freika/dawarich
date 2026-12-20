# frozen_string_literal: true

# Redis-based debouncer for near real-time track generation.
#
# This service prevents excessive track generation by coalescing rapid point
# arrivals into a single job execution. When points arrive in quick succession
# (e.g., from OwnTracks or Overland), the debouncer delays processing until
# the burst settles.
#
# How it works:
# 1. First call sets a Redis key and schedules a job after DEBOUNCE_DELAY
# 2. Subsequent calls extend the key's TTL (sliding window) but don't schedule new jobs
# 3. When the job runs, it clears the key and processes all accumulated points
#
# This ensures tracks are generated quickly (< 1 minute) while avoiding:
# - Duplicate track generation for the same points
# - Excessive Sidekiq jobs during high-frequency updates
# - Race conditions between overlapping track generations
#
# Used by:
# - Points::Intake
#
class Tracks::RealtimeDebouncer
  DEBOUNCE_DELAY = 45.seconds
  REDIS_KEY_TTL = 2.minutes
  # A busy queue can start the job after the debounce key is gone.
  ARRIVALS_TTL = Tracks::IncrementalGenerator::LOOKBACK_HOURS.hours

  def initialize(user_id)
    @user_id = user_id
  end

  def trigger(incoming_ids: [])
    redis_pool.with do |redis|
      key = redis_key
      scheduled = redis.multi do |batch|
        batch.set(key, 1, nx: true, ex: REDIS_KEY_TTL.to_i)
        batch.expire(key, REDIS_KEY_TTL.to_i)
        hold(batch, incoming_ids)
      end.first
      Tracks::RealtimeGenerationJob.set(wait: DEBOUNCE_DELAY).perform_later(@user_id) if scheduled
    end
  end

  # Arrivals that got no track yet wait here for the next run.
  def keep(incoming_ids)
    redis_pool.with { |redis| redis.multi { |batch| hold(batch, incoming_ids) } } if incoming_ids.any?
  end

  def clear
    redis_pool.with do |redis|
      redis.multi do |batch|
        batch.smembers(arrivals_key)
        batch.del(redis_key, arrivals_key)
      end.first.map!(&:to_i)
    end
  end

  private

  def hold(batch, incoming_ids)
    incoming_ids.each_slice(1000) { |ids| batch.sadd(arrivals_key, *ids) }
    batch.expire(arrivals_key, ARRIVALS_TTL.to_i)
  end

  def arrivals_key
    "#{redis_key}:arrivals"
  end

  def redis_key
    "track_realtime:user:#{@user_id}"
  end

  def redis_pool
    Sidekiq.redis_pool
  end
end
