# frozen_string_literal: true

class Tracks::MapMatchJob < ApplicationJob
  MAX_ATTEMPTS = 5

  queue_as :map_matching
  sidekiq_options retry: false
  self.enqueue_after_transaction_commit = true

  def perform(track_id, digest, backfill: false)
    track = Track.find_by(id: track_id)
    return unless current?(track, digest)

    @provider = ::MapMatching::Provider.current
    return release_claim(track, digest) unless processing_allowed?(track)

    input = ::MapMatching::Input.new(track, provider:)
    return release_claim(track, digest) unless ::MapMatching::Fingerprint.call(input) == digest

    # A queue delay or a retry can outlive the live window.
    return release_claim(track, digest) unless backfill || Tracks::MapMatching::LivePoints.cover?(input)

    # Each historical chunk has exactly one reserved request. Avoid a second
    # charge if Sidekiq delivers the same job twice or a gateway times out.
    return if backfill && !Sidekiq.redis { |r| r.set("map_matching:history:#{job_id}", 1, nx: true, ex: 1.day.to_i) }

    processor = ::MapMatching::Processor.new(input, completed: completed_portions(track))
    result = processor.call
    publish(track, digest, result)
  rescue ::MapMatching::Atlas::Client::RetryableError => e
    if !backfill && executions < MAX_ATTEMPTS
      checkpoint(track, digest, processor)
      schedule_retry(track_id, digest, e.retry_after.presence || polynomial_wait)
    else
      self.class.publish_failure(track_id, digest, e, attempt: executions, provider_name: provider.name, job_id:)
    end
  rescue ::MapMatching::Atlas::Client::Error => e
    raise if e.transient?

    self.class.publish_failure(track_id, digest, e, attempt: executions, provider_name: provider.name, job_id:)
  end

  def self.publish_failure(track_id, digest, error, attempt:, provider_name:, job_id:)
    track = Track.find_by(id: track_id)
    return unless track

    track.with_lock do
      track.reload
      next unless current_claim?(track, digest, job_id)

      code = error.respond_to?(:code) ? error.code : 'enqueue_failed'
      status = error.respond_to?(:status) ? error.status : nil
      track.write_map_matching!(
        {
          matched_path: nil,
          map_matching_status: :failed,
          map_matching_data: {
            schema_version: ::MapMatching::Processor::SCHEMA_VERSION,
            policy_version: ::MapMatching::QualityPolicy::VERSION,
            provider: { name: provider_name },
            segments: [],
            error: { code:, status:, attempt:, message: code }.compact
          },
          map_matched_at: Time.current
        },
        broadcast: true
      )
      ::MapMatching::Metrics.published(:failed, [])
      Rails.logger.warn(
        "event=map_matching.failed track_id=#{track.id} digest=#{digest.first(12)} " \
        "code=#{code} status=#{status} attempt=#{attempt}"
      )
    end
  end

  def self.current_claim?(track, digest, job_id)
    track&.map_matching_status_pending? && track.map_matching_input_digest == digest &&
      track.map_matching_data.fetch('job_id', job_id) == job_id
  end

  private

  attr_reader :provider

  def processing_allowed?(track)
    provider.enabled? && ::MapMatching::Provider.processing_allowed?(track.user)
  end

  def release_claim(track, digest)
    track.with_lock do
      track.write_map_matching!(Track.empty_map_matching, broadcast: true) if current?(track, digest)
    end
  end

  def current?(track, digest)
    self.class.current_claim?(track, digest, job_id)
  end

  # A gateway retry must not resubmit successful, billable ChibiGeo requests.
  # The pending claim binds these results to the input, provider and policy.
  # Publishing a result or replacing the claim discards the temporary geometry.
  def completed_portions(track)
    return [] unless provider.name == 'chibigeo'

    Array(track.map_matching_data['completed_portions']).map(&:deep_symbolize_keys)
  end

  def checkpoint(track, digest, processor)
    return unless provider.name == 'chibigeo' && processor&.outcomes.present?

    track.with_lock do
      next unless current?(track, digest)
      next if completed_portions(track).size >= processor.outcomes.size

      track.update_columns(map_matching_data: track.map_matching_data.merge('completed_portions' => processor.outcomes))
    end
  end

  def schedule_retry(track_id, digest, wait)
    return if retry_job(wait:)

    raise enqueue_error || ActiveJob::EnqueueError.new('Could not retry map matching')
  rescue StandardError => e
    self.class.publish_failure(track_id, digest, e, attempt: executions, provider_name: provider.name, job_id:)
    ExceptionReporter.call(e, "Failed to retry map matching for track #{track_id}")
  end

  def polynomial_wait
    (executions**4) + 2
  end

  def publish(track, digest, result)
    track.with_lock do
      track.reload
      return unless current?(track, digest)

      track.write_map_matching!(
        {
          matched_path: result.path,
          map_matching_status: result.status,
          map_matching_data: result.data,
          map_matched_at: Time.current
        },
        broadcast: true
      )
      ::MapMatching::Metrics.published(result.status, result.data[:segments])
      Rails.logger.info(
        "event=map_matching.completed track_id=#{track.id} digest=#{digest.first(12)} " \
        "status=#{result.status}"
      )
    end
  end
end
