# frozen_string_literal: true

module Imports
  # Queues track generation for the points of one import that no track owns yet.
  module TrackGeneration
    module_function

    def schedule(import)
      count, min_ts, max_ts = import.points.pick(Arel.sql('COUNT(*), MIN(timestamp), MAX(timestamp)'))
      return if count.to_i < 2 || min_ts.nil?

      Tracks::ParallelGeneratorJob.perform_later(
        import.user_id,
        start_at: Time.zone.at(min_ts),
        end_at: Time.zone.at(max_ts),
        mode: :bulk,
        untracked_only: true
      )
    end
  end
end
