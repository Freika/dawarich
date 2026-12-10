# frozen_string_literal: true

class EnqueuePointsWithoutCoordinatesCleanup < ActiveRecord::Migration[8.1]
  ENQUEUED_KEY = 'points_without_coordinates_cleanup_enqueued'
  MANUAL_START = 'DataMigrations::DeletePointsWithoutCoordinatesJob.perform_later'

  def up
    connection.transaction do
      connection.execute('SELECT pg_advisory_xact_lock(20261210200000)')
      metadata = connection.pool.internal_metadata
      next if metadata[ENQUEUED_KEY] == 'true'

      job = DataMigrations::DeletePointsWithoutCoordinatesJob.perform_later
      raise 'the job queue rejected it' unless job.try(:successfully_enqueued?)

      metadata[ENQUEUED_KEY] = 'true'
    end
  rescue NameError
    raise
  rescue StandardError => e
    Rails.logger.warn(
      "[Migration] Could not enqueue DeletePointsWithoutCoordinatesJob (#{e.class}: #{e.message}). " \
      "Start it later with: #{MANUAL_START}"
    )
  end

  # Deleted points have no location to restore.
  def down; end
end
