# frozen_string_literal: true

module Tracks
  module MapMatching
    # Bulk syncs and restored recordings can have no import_id. Keep positive
    # evidence of live inserts across batches, separate from public-link arrivals.
    class LivePoints
      WINDOW = Tracks::IncrementalGenerator::LOOKBACK_HOURS.hours

      def self.record(user_id, ids)
        return if ids.empty?

        key = "map_matching:live:#{user_id}"
        now = Time.current.to_i
        Sidekiq.redis do |redis|
          redis.multi do |batch|
            batch.zremrangebyscore(key, '-inf', now - WINDOW.to_i)
            ids.each_slice(1000) { |slice| batch.zadd(key, *slice.flat_map { |id| [now, id] }) }
            batch.expire(key, WINDOW.to_i)
          end
        end
      end

      def self.cover?(input)
        track = input.track
        cutoff = WINDOW.ago.to_i
        return false if input.points.empty? || track.start_at.to_i < cutoff || input.points.first.timestamp < cutoff
        return false if track.points.where.not(import_id: nil).exists?

        Sidekiq.redis do |redis|
          input.points.each_slice(1000).all? do |slice|
            scores = redis.call('ZMSCORE', "map_matching:live:#{track.user_id}", *slice.map(&:id))
            scores.all? { |score| score && score.to_i >= cutoff }
          end
        end
      end
    end
  end
end
