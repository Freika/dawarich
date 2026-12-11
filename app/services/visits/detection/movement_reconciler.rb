# frozen_string_literal: true

module Visits
  module Detection
    # Enforces the timeline partition against transportation evidence: a
    # minute is never both "driving" and "visiting". Confident moving
    # segments veto fragments they cover (road stops can't become visits),
    # stay boundaries snap to adjacent movement edges (GPS cold start on
    # arrival, warm-up on departure), and stationary segments corroborate.
    # Movement is adjacent only when no other fragment lies between it and the
    # boundary, so neighbouring fragments never stretch across each other.
    class MovementReconciler
      MOVING_MODES_EXCLUDED = %w[stationary unknown].freeze
      CONFIDENT_MIN = 0.5
      VETO_OVERLAP_FRACTION = 0.5

      def initialize(policy)
        @policy = policy
      end

      def call(fragments, segments)
        moving = segments.select { |s| moving?(s) && confident?(s) }
        stationary = segments.select { |s| s.mode == 'stationary' }

        kept = fragments.reject { |fragment| vetoed?(fragment, moving) }

        kept.each_with_index.map do |fragment, index|
          current = fragment.dup
          earliest = kept[index - 1][:end_ts] if index.positive?
          latest = kept[index + 1]&.fetch(:start_ts)
          snap_start(current, moving, earliest)
          snap_end(current, moving, latest)
          current[:corroborated] = stationary.any? { |s| overlap_s(current, s).positive? }
          current
        end
      end

      private

      attr_reader :policy

      def moving?(segment)
        MOVING_MODES_EXCLUDED.exclude?(segment.mode)
      end

      # Legacy segments without a posterior score count as confident, matching
      # the timeline display gate (Timeline::DayAssembler).
      def confident?(segment)
        segment.corrected || segment.confidence.nil? || segment.confidence >= CONFIDENT_MIN
      end

      def vetoed?(fragment, moving)
        duration = fragment[:end_ts] - fragment[:start_ts]

        moving.any? do |segment|
          contained = segment.start_ts <= fragment[:start_ts] && segment.end_ts >= fragment[:end_ts]
          contained || (duration.positive? && overlap_s(fragment, segment) >= duration * VETO_OVERLAP_FRACTION)
        end
      end

      # Arrival edge: movement that ended shortly after the first fix trims
      # the start forward; movement that ended shortly before the first fix,
      # after the previous fragment, extends the start back over the
      # cold-start silence. Both moves are bounded by snap_max_s. A longer
      # overlap is not GPS settling but a disagreement between the segment and
      # the stay's own co-located fixes; the fixes win and the boundary stays
      # where it is. That can leave up to half of a fragment overlapping a
      # moving segment (a larger share is vetoed). A refused trim also blocks
      # the extend, which would otherwise jump back over the refused segment
      # onto the one before it.
      def snap_start(fragment, moving, earliest)
        trim = moving.select do |s|
          straddles?(s, fragment[:start_ts]) && s.end_ts < fragment[:end_ts] &&
            (s.end_ts - fragment[:start_ts]) <= policy.snap_max_s
        end.map(&:end_ts).max
        fragment[:start_ts] = trim if trim

        return if moving.any? { |s| straddles?(s, fragment[:start_ts]) }

        extend_to = moving.select do |s|
          s.end_ts <= fragment[:start_ts] && (fragment[:start_ts] - s.end_ts) <= policy.snap_max_s
        end.map(&:end_ts).max
        return if extend_to.nil? || (earliest && extend_to < earliest)

        fragment[:start_ts] = extend_to if extend_to < fragment[:start_ts]
      end

      # Departure edge, symmetric to snap_start.
      def snap_end(fragment, moving, latest)
        trim = moving.select do |s|
          s.start_ts > fragment[:start_ts] && straddles?(s, fragment[:end_ts]) &&
            (fragment[:end_ts] - s.start_ts) <= policy.snap_max_s
        end.map(&:start_ts).min
        fragment[:end_ts] = trim if trim

        return if moving.any? { |s| straddles?(s, fragment[:end_ts]) }

        extend_to = moving.select do |s|
          s.start_ts >= fragment[:end_ts] && (s.start_ts - fragment[:end_ts]) <= policy.snap_max_s
        end.map(&:start_ts).min
        return if extend_to.nil? || (latest && extend_to > latest)

        fragment[:end_ts] = extend_to if extend_to > fragment[:end_ts]
      end

      # The segment runs across `instant`: it started before it and ends after it. The trim and the
      # guard that blocks the extend after a refused trim must use this same test.
      def straddles?(segment, instant)
        segment.start_ts < instant && segment.end_ts > instant
      end

      def overlap_s(fragment, segment)
        [[fragment[:end_ts], segment.end_ts].min - [fragment[:start_ts], segment.start_ts].max, 0].max
      end
    end
  end
end
