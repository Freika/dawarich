# frozen_string_literal: true

class EnqueuePointsWithoutCoordinatesCleanup < ActiveRecord::Migration[8.1]
  ENQUEUED_KEY = 'points_without_coordinates_cleanup_enqueued'

  def up
    metadata = connection.pool.internal_metadata
    return if metadata[ENQUEUED_KEY] == 'true'

    DataMigrations::DeletePointsWithoutCoordinatesJob.perform_later
    metadata[ENQUEUED_KEY] = 'true'
  end

  # Deleted points have no location to restore.
  def down; end
end
