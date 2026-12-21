# frozen_string_literal: true

module Trips
  module Detection
    class Merge
      def self.eligible(user)
        trips = user.trips.replaceable_by_detection.where(demo: false)
        user.plan_restricted? ? trips.where(started_at: user.data_window_start..) : trips
      end

      def self.groups(user)
        candidates = eligible(user).pluck(:id).to_set
        return [] if candidates.size < 2

        periods = user.trips.order(:started_at, :id).pluck(:id, :started_at, :ended_at)
        latest_end = nil
        timeline = periods.each_with_index.map do |(id, start, finish), index|
          following = periods[index + 1]
          overlaps = (latest_end && start <= latest_end) || (following && finish >= following.second)
          latest_end = [latest_end, finish].compact.max
          id if !overlaps && candidates.include?(id)
        end
        timeline.reverse.slice_when { |a, b| a.nil? || b.nil? }.select { |group| group.size > 1 }
      end

      def initialize(user, ids)
        @user = user
        @ids = ids
      end

      def call
        return unless ids.is_a?(Array) && ids.size >= 2 && ids.all? { |id| /\A[1-9]\d*\z/.match?(id.to_s) }

        result = nil
        RunLock.try_with(user.id) { result = Trip.transaction { merge } }
        result&.enqueue_calculation_jobs
        result
      end

      private

      attr_reader :user, :ids

      def merge
        trips = self.class.eligible(user).where(id: ids).order(:started_at, :id).lock.to_a
        return unless trips.size == ids.size
        return if trips.each_cons(2).any? { |left, right| left.ended_at >= right.started_at }

        first = trips.first
        finish = trips.last.ended_at
        # Check the whole timeline, including trips hidden by filters or pagination.
        return if user.trips.where.not(id: ids).where('started_at <= ? AND ended_at >= ?', finish,
                                                      first.started_at).exists?

        # Queue after commit. Mark the pending calculation so the redirect
        # to the detail page does not schedule another one for the empty path.
        now = Time.current
        first.skip_calculation_enqueue = true
        first.update!(ended_at: finish, user_edited_at: now, last_recalculated_at: now,
                      path: nil, distance: nil, visited_countries: {})
        # These periods are covered by the edited trip. They are not dismissals.
        trips.drop(1).each(&:destroy!)
        first
      end
    end
  end
end
