# frozen_string_literal: true

class Immich::EnrichScanJob < ApplicationJob
  queue_as :default
  sidekiq_options retry: false

  TTL = 2.minutes.to_i

  # Renew the lease when the worker starts, even if it spent most of the TTL in the queue.
  CLAIM = <<~LUA
    if redis.call('GET', KEYS[1]) ~= 'queued:' .. ARGV[1] then return 0 end
    redis.call('SET', KEYS[1], ARGV[1], 'EX', ARGV[2])
    return 1
  LUA

  # Only the owning job may release the slot or replace the last result.
  FINISH = <<~LUA
    if redis.call('GET', KEYS[1]) ~= ARGV[1] then return end
    if ARGV[2] then redis.call('SET', KEYS[2], ARGV[2], 'EX', ARGV[3]) end
    redis.call('DEL', KEYS[1])
  LUA

  def self.start(user_id, **options)
    job = new(user_id, **options)
    token = "queued:#{job.job_id}"
    acquired = Sidekiq.redis { |redis| redis.set(key(user_id), token, nx: true, ex: TTL) }
    return unless acquired

    raise ActiveJob::EnqueueError unless job.enqueue

    job.job_id
  rescue StandardError
    finish(user_id, token) if acquired
    raise
  end

  def self.status(user_id, scan_id)
    Sidekiq.redis do |redis|
      token = redis.get(key(user_id))
      next :pending if token == scan_id || token == "queued:#{scan_id}"

      stored = redis.get(result_key(user_id))
      next unless stored

      data = JSON.parse(stored)
      data['result'] if data['scan_id'] == scan_id
    end
  end

  def self.key(user_id) = "immich:scan:#{user_id}"
  def self.result_key(user_id) = "#{key(user_id)}:result"

  def self.finish(user_id, scan_id, result = nil)
    args = [scan_id]
    args.push({ scan_id:, result: }.to_json, TTL) if result
    Sidekiq.redis { |redis| redis.call('EVAL', FINISH, 2, key(user_id), result_key(user_id), *args) }
  end

  def perform(user_id, **options)
    claimed = Sidekiq.redis { |redis| redis.call('EVAL', CLAIM, 1, self.class.key(user_id), job_id, TTL) }
    return unless claimed == 1

    user = find_user_or_skip(user_id)
    return unless user&.full_access?

    result = scan(user, options)
  ensure
    self.class.finish(user_id, job_id, result) if claimed == 1
  end

  private

  def scan(user, options)
    Immich::EnrichScan.new(user, **options).call
  rescue StandardError => e
    Rails.logger.warn("Immich scan failed (#{e.class.name})")
    { error: I18n.t('services.immich.enrich_scan.failed_to_fetch_photos_from_immich') }
  end
end
