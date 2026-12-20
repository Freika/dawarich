# frozen_string_literal: true

require 'sidekiq/api'

# Each pass queues one batch, then puts its continuation behind the lookups.
# Import completions and the nightly sweep share the same queue budget.
class Points::BackfillReverseGeocodingJob < ApplicationJob
  queue_as :reverse_geocoding

  BATCH_SIZE = 1_000
  RETRY_DELAY = 30.seconds
  LOCK_KEY = 'geocoding:backfill:dispatch'
  RELEASE_LOCK = <<~LUA
    if redis.call('GET', KEYS[1]) == ARGV[1] then return redis.call('DEL', KEYS[1]) end
  LUA

  def perform(import_id: nil, after_id: 0)
    config = Geocoding::Config.resolved_config
    return unless config.enabled?
    return Points::ResumeReverseGeocodingJob.schedule(config) if Geocoding::Cooldown.active?(config)

    cursor = dispatch(config, import_id, after_id)
    return if cursor.nil?

    # Contention or a full queue leaves the cursor unchanged.
    job = cursor == after_id ? self.class.set(wait: RETRY_DELAY) : self.class
    job.perform_later(import_id:, after_id: cursor)
  end

  private

  def dispatch(config, import_id, after_id)
    token = SecureRandom.uuid
    acquired = Sidekiq.redis { |redis| redis.set(LOCK_KEY, token, nx: true, ex: 60) }
    return after_id unless acquired

    limit = capacity(config)
    return after_id unless limit.positive?

    pending = Point.not_reverse_geocoded.complete.where('id > ?', after_id)
    pending = pending.where(import_id:) if import_id
    users_by_point = pending.order(:id).limit(limit).pluck(:id, :user_id).to_h
    return if users_by_point.empty?

    ids = users_by_point.keys
    claimed = ReverseGeocodingJob.enqueue_points(ids)
    users_by_point.values_at(*claimed).uniq.each { |user_id| Cache::InvalidateUserCaches.new(user_id).call }
    # Even a fully claimed batch must advance past those rows.
    ids.last if ids.size == limit
  ensure
    Sidekiq.redis { |redis| redis.call('EVAL', RELEASE_LOCK, 1, LOCK_KEY, token) } if acquired
  end

  def capacity(config)
    # A slow provider should only have about half a minute of work queued.
    target = config.rps ? (config.rps * 30).ceil.clamp(1, BATCH_SIZE) : BATCH_SIZE
    target - Sidekiq::Queue.new(queue_name).size
  end
end
