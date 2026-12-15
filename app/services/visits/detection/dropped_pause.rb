# frozen_string_literal: true

module Visits
  module Detection
    # A tracking pause can follow so few fixes that no visit came of them, so a
    # later window has no stored visit to reach back to. When the window opens
    # inside such a silence, the pipeline's own rules decide whether the fixes
    # that ended it continue the stay. A stay cut off at the end of a user's own
    # visit follows the same rules, so both find the same start.
    class DroppedPause
      FIX_COLUMNS = [:timestamp, Arel.sql('ST_Y(lonlat::geometry)'), Arel.sql('ST_X(lonlat::geometry)')].freeze

      def initialize(user, earliest:, start_at:, end_at:, policy:)
        @user = user
        @earliest = earliest
        @start_at = start_at
        @end_at = end_at
        @policy = policy
      end

      # Where the window must start to see the whole stay, nil when no stay
      # reaches into it. That is the first fix, or the end of the movement the
      # arrival snaps back to: without that segment in the window the stay
      # would start later than in a wider run.
      def stay_start
        resumed_ts = resumed_after_silence
        start_of_stay_seen_by(resumed_ts) if resumed_ts
      end

      # The same without a pause: a stay already known to continue.
      def stay_start_after_cut
        resumed_ts = eligible_fixes.where(timestamp: start_at..end_at).minimum(:timestamp)
        start_of_stay_seen_by(resumed_ts) if resumed_ts
      end

      private

      attr_reader :user, :earliest, :start_at, :end_at, :policy

      def start_of_stay_seen_by(resumed_ts)
        # The first fix alone can be off; the fixes soon after it place the stay.
        settled_ts = [resumed_ts + policy.sweep_gap_s, end_at].min
        evidence = CandidateLoader.new(user, start_at: earliest, end_at: settled_ts, policy: policy).call
        fragments = GapBridger.new(policy).call(DwellSweep.new(policy).call(evidence[:points]))
        stay = fragments.find { |fragment| fragment[:end_ts] >= start_at }
        return unless stay

        snapped = MovementReconciler.new(policy).call(fragments, evidence[:segments])
                                    .find { |fragment| fragment[:point_ids] == stay[:point_ids] }
        [stay, snapped].compact.pluck(:start_ts).min
      end

      # Two index probes keep the day before unread on almost every run.
      def resumed_after_silence
        return if start_at <= earliest

        paused_ts, *paused_at = eligible_fixes.where(timestamp: earliest...start_at).order(timestamp: :desc)
                                              .pick(*FIX_COLUMNS)
        return unless paused_ts

        resumed_ts, *resumed_at = eligible_fixes.where(timestamp: start_at..end_at).order(:timestamp).pick(*FIX_COLUMNS)
        return unless resumed_ts && resumed_ts - paused_ts > policy.sweep_gap_s

        resumed_ts if GeoDistance.meters(paused_at, resumed_at) <= joinable_distance_m
      end

      def eligible_fixes = CandidateLoader.eligible_points(user)

      # Fixes further apart than this are never worth reading the day before.
      def joinable_distance_m
        [GapBridger::RESUME_NEAR_STOP_M, policy.stay_radius_m * 4].max
      end
    end
  end
end
