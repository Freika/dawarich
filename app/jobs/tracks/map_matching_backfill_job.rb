# frozen_string_literal: true

class Tracks::MapMatchingBackfillJob < ApplicationJob
  queue_as :map_matching
  sidekiq_options retry: false

  MAX_REQUESTS = 1000
  BATCH_SIZE = 10

  def perform(user_id, provider, remaining, before_id = nil)
    user = find_user_or_skip(user_id)
    return unless user && remaining.between?(1, MAX_REQUESTS)
    return unless MapMatching::Provider.enabled? && MapMatching::Provider.destination == provider
    return unless MapMatching::Provider.processing_allowed?(user)
    # A redelivered scan must not allocate the same page's budget again.
    return unless Sidekiq.redis { |r| r.set("map_matching:scan:#{job_id}", 1, nx: true, ex: 1.day.to_i) }

    scope = user.tracks.where(demo: false)
    abandoned = scope.map_matching_status_pending.where(
      "(map_matching_data->>'claimed_at')::timestamptz <= ?", Tracks::MapMatching::Enqueuer::STALE_CLAIM_AFTER.ago
    )
    scope = scope.where(map_matching_status: nil).or(abandoned)
    scope = scope.where(id: ...before_id) if before_id
    tracks = scope.reorder(id: :desc).limit(BATCH_SIZE).to_a
    tracks.each do |track|
      break if remaining.zero?

      Tracks::MapMatching::Enqueuer.call(track, backfill_provider: provider) do |requests|
        next false if requests > remaining

        remaining -= requests
        true
      end
    end
    return if remaining.zero? || tracks.size < BATCH_SIZE

    self.class.set(wait: 1.minute).perform_later(user_id, provider, remaining, tracks.last.id)
  end
end
