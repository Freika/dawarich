# frozen_string_literal: true

# Since 1.22.0 tracks ended up to a whole stop radius before a stop and left out slow
# walks (#4037, #4034, #4003). The job gives those points back to the tracks of the last
# 12 months. It only adds points, so shared tracks and corrected segments stay.
class EnqueueTrackStopEdgesRepair < ActiveRecord::Migration[8.1]
  ENQUEUED_KEY = 'track_stop_edges_repair_enqueued'
  MANUAL_START = 'DataMigrations::ReattachUntrackedPointsJob.perform_later'

  def up
    connection.transaction do
      connection.execute('SELECT pg_advisory_xact_lock(20261216130000)')
      metadata = connection.pool.internal_metadata
      next if metadata[ENQUEUED_KEY] == 'true'

      job = DataMigrations::ReattachUntrackedPointsJob.perform_later
      raise 'the job queue rejected it' unless job.try(:successfully_enqueued?)

      metadata[ENQUEUED_KEY] = 'true'
    end
  rescue NameError
    raise
  rescue StandardError => e
    Rails.logger.warn(
      "[Migration] Could not enqueue ReattachUntrackedPointsJob (#{e.class}: #{e.message}). " \
      "Start it later with: #{MANUAL_START}"
    )
  end

  # The points given back belong to the tracks; there is nothing to restore.
  def down; end
end
