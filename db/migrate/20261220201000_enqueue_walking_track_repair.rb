# frozen_string_literal: true

# Repair missing walking points, including walks that produced no track at all.
# Replaying the migration must not fan out another year of generation.
class EnqueueWalkingTrackRepair < ActiveRecord::Migration[8.1]
  ENQUEUED_KEY = DataMigrations::ReattachUntrackedPointsJob::WALKING_REPAIR_KEY

  def up
    connection.transaction do
      connection.execute('SELECT pg_advisory_xact_lock(20261220201000)')
      metadata = connection.pool.internal_metadata
      next if metadata[ENQUEUED_KEY].present?

      job = DataMigrations::ReattachUntrackedPointsJob.perform_later(include_trackless: true)
      raise 'the job queue rejected the walking track repair' unless job.try(:successfully_enqueued?)

      metadata[ENQUEUED_KEY] = Time.current.utc.iso8601(9)
    end
  end

  def down; end
end
