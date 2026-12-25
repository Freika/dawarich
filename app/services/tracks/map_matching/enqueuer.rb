# frozen_string_literal: true

module Tracks
  module MapMatching
    class Enqueuer
      STALE_CLAIM_AFTER = 1.hour
      SETTLE_TIME = 5.minutes

      def self.for_arrivals(user, incoming_ids)
        return if incoming_ids.empty? || !::MapMatching::Provider.enabled?

        track_ids = user.points.where(id: incoming_ids).where.not(track_id: nil).select(:track_id)
        user.tracks.where(id: track_ids).find_each { |track| call(track, arrivals: incoming_ids) }
      rescue StandardError => e
        ExceptionReporter.call(e, "Failed to prepare live matching for user #{user.id}")
      end

      def self.invalidate_if_changed(track)
        return unless track.map_matching_input_digest? || ::MapMatching::Provider.enabled?

        track.with_lock do
          next unless track.map_matching_input_digest?

          digest = ::MapMatching::Fingerprint.call(::MapMatching::Input.new(track))
          if digest != track.map_matching_input_digest
            track.write_map_matching!(Track.empty_map_matching, broadcast: true)
          end
        end
      end

      def self.call(track, backfill_provider: nil, arrivals: nil, &reserve)
        new(track, backfill_provider, arrivals).call(&reserve)
      rescue StandardError => e
        track_id = track&.id
        ExceptionReporter.call(e, "Failed to prepare map matching for track #{track_id}")
        false
      end

      def initialize(track, backfill_provider = nil, arrivals = nil)
        @arrivals = arrivals
        @backfill_provider = backfill_provider
        @track = track
      end

      def call(&reserve)
        return false unless track&.persisted?
        return false unless ::MapMatching::Provider.enabled? || track.map_matching_input_digest?

        # A separate instance preserves previously_new_record? for boundary merges.
        # Read segments and compute the digest only after acquiring the row lock.
        digest = Track.transaction do
          @track = Track.lock.find_by(id: track.id)
          next if track.nil? || track.demo?

          @provider = ::MapMatching::Provider.current
          next if backfill_provider && !backfill_allowed?

          prepare_claim(&reserve)
        end

        return false if digest.blank?

        ActiveRecord.after_all_transactions_commit { enqueue(digest) }
        true
      end

      private

      attr_reader :track, :backfill_provider, :provider

      def backfill_allowed?
        return false if backfill_provider != provider.destination
        return true unless track.map_matching_status

        track.map_matching_status_pending? && !live_claim?(track.map_matching_input_digest)
      end

      def prepare_claim
        input = ::MapMatching::Input.new(track, provider:)
        unless backfill_provider
          return if @arrivals.blank? || !@arrivals.intersect?(input.points.map(&:id))
          return unless LivePoints.cover?(input)
        end

        digest = ::MapMatching::Fingerprint.call(input)
        unless provider.enabled? && ::MapMatching::Provider.processing_allowed?(track.user)
          if track.map_matching_input_digest? && track.map_matching_input_digest != digest
            track.write_map_matching!(Track.empty_map_matching)
          end
          return
        end

        return publish_skipped(digest, input) unless input.eligible?
        return if current_result?(digest) || live_claim?(digest)
        return if backfill_provider && !yield(::MapMatching::Chunks.call(input).count(&:eligible?))

        @job = Tracks::MapMatchJob.new(track.id, digest, backfill: backfill_provider.present?)
        track.write_map_matching!(
          {
            matched_path: nil,
            map_matching_status: :pending,
            map_matching_input_digest: digest,
            map_matching_data: { claimed_at: Time.current.utc.iso8601, job_id: @job.job_id },
            map_matched_at: nil
          }
        )
        digest
      end

      def live_claim?(digest)
        return false unless track.map_matching_status_pending? && track.map_matching_input_digest == digest

        claimed_at = Time.zone.parse(track.map_matching_data['claimed_at'].to_s)
        claimed_at.present? && claimed_at > STALE_CLAIM_AFTER.ago
      end

      def current_result?(digest)
        track.map_matching_input_digest == digest && track.map_matching_result? &&
          track.map_matching_data['policy_version'] == ::MapMatching::QualityPolicy::VERSION
      end

      def enqueue(digest)
        now = Time.current
        settled_at = [track.end_at, now].min + SETTLE_TIME
        @job.scheduled_at = settled_at if !backfill_provider && settled_at > now
        return if @job.enqueue

        raise @job.enqueue_error || ActiveJob::EnqueueError.new('Could not enqueue map matching')
      rescue StandardError => e
        Tracks::MapMatchJob.publish_failure(track.id, digest, e, attempt: 0, provider_name: provider.name,
                                             job_id: @job.job_id)
        ExceptionReporter.call(e, "Failed to enqueue map matching for track #{track.id}")
        false
      end

      def publish_skipped(digest, input)
        return false if track.map_matching_status_skipped? && track.map_matching_input_digest == digest

        result = ::MapMatching::Processor.skipped(input)
        track.write_map_matching!(
          {
            matched_path: nil,
            map_matching_status: result.status,
            map_matching_input_digest: digest,
            map_matching_data: result.data,
            map_matched_at: Time.current
          }
        )
        ::MapMatching::Metrics.published(result.status, result.data[:segments])
        false
      end
    end
  end
end
