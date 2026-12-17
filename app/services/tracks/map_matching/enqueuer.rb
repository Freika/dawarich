# frozen_string_literal: true

module Tracks
  module MapMatching
    class Enqueuer
      STALE_CLAIM_AFTER = 1.hour

      def self.call(track)
        new(track).call
      rescue StandardError => e
        track_id = track&.id
        ExceptionReporter.call(e, "Failed to prepare map matching for track #{track_id}")
        false
      end

      def initialize(track)
        @track = track
      end

      def call
        return false unless track&.persisted?
        return false unless ::MapMatching::Provider.enabled? || track.map_matching_input_digest?

        # A separate instance preserves previously_new_record? for boundary merges.
        # Read segments and compute the digest only after acquiring the row lock.
        digest = Track.transaction do
          @track = Track.lock.find_by(id: track.id)
          next if track.nil? || track.demo?

          prepare_claim
        end

        digest.present? && !!enqueue(digest)
      end

      private

      attr_reader :track

      def prepare_claim
        input = ::MapMatching::Input.new(track)
        digest = ::MapMatching::Fingerprint.call(input)
        unless ::MapMatching::Provider.enabled? && ::MapMatching::Provider.processing_allowed?(track.user)
          if track.map_matching_input_digest? && track.map_matching_input_digest != digest
            track.write_map_matching!(Track.empty_map_matching)
          end
          return
        end

        return publish_skipped(digest, input) unless input.eligible?
        return if current_result?(digest) || live_claim?(digest)

        track.write_map_matching!(
          {
            matched_path: nil,
            map_matching_status: :pending,
            map_matching_input_digest: digest,
            map_matching_data: { claimed_at: Time.current.iso8601 },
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
        Tracks::MapMatchJob.perform_later(track.id, digest)
      rescue StandardError => e
        Tracks::MapMatchJob.publish_failure(track.id, digest, e, attempt: 0)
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
