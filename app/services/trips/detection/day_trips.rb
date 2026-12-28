# frozen_string_literal: true

module Trips
  module Detection
    # Measure time from the last reading at Home to the first reading back.
    # Require two distinct far readings on the same device to reject GPS spikes.
    class DayTrips
      def initialize(user, settings)
        @user = user
        @settings = settings
        @zone = Time.find_zone!(user.timezone_iana)
      end

      def call(runs, overnight:)
        periods = runs.filter_map { |run| period_for(run) }.sort_by(&:started_at)
        return [] if periods.empty?

        blocked = excluded_visits + overnight.map { |trip| [trip.started_at, trip.ended_at] }
        reject_overlaps(merge_overlaps(periods), blocked)
      end

      private

      attr_reader :user, :settings, :zone

      def period_for(run)
        start = run.home_before_at
        finish = run.home_after_at
        return unless run.closed && start && finish
        return unless start < run.first_far_at && run.first_far_at < run.last_far_at && run.last_far_at < finish
        return unless start.in_time_zone(zone).to_date == finish.in_time_zone(zone).to_date
        return if finish - start < settings.hours.hours

        Candidates::Candidate.new(started_at: start, ended_at: finish)
      end

      # Multiple devices or repeated crossings of the distance threshold can
      # describe the same outing. A shared Home reading separates two outings.
      def merge_overlaps(periods)
        periods.each_with_object([]) do |period, merged|
          previous = merged.last
          if previous && period.started_at < previous.ended_at
            merged[-1] = previous.with(ended_at: [previous.ended_at, period.ended_at].max)
          else
            merged << period
          end
        end
      end

      # Both lists are chronological. Once a visit ends before the current
      # outing it cannot block any later outing, even with years of commutes.
      def reject_overlaps(periods, blocked)
        blocked.sort_by!(&:first)
        index = 0
        periods.reject do |period|
          index += 1 while blocked[index] && blocked[index].last < period.started_at
          blocked[index] && blocked[index].first <= period.ended_at
        end
      end

      def excluded_visits
        tags = settings.excluded_tag_ids
        return [] if tags.empty?

        places = user.places.not_archived.with_tags(tags).select(:id)
        user.visits.active.where(place_id: places, demo: false).pluck(:started_at, :ended_at)
      end
    end
  end
end
