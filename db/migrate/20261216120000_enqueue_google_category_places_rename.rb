# frozen_string_literal: true

class EnqueueGoogleCategoryPlacesRename < ActiveRecord::Migration[8.1]
  ENQUEUED_KEY = 'google_category_places_rename_enqueued'
  MANUAL_START = 'DataMigrations::RenameGoogleCategoryPlacesJob.perform_later'

  def up
    connection.transaction do
      connection.execute('SELECT pg_advisory_xact_lock(20261216120000)')
      metadata = connection.pool.internal_metadata
      next if metadata[ENQUEUED_KEY] == 'true'

      job = DataMigrations::RenameGoogleCategoryPlacesJob.perform_later
      raise 'the job queue rejected it' unless job.try(:successfully_enqueued?)

      metadata[ENQUEUED_KEY] = 'true'
    end
  rescue NameError
    raise
  rescue StandardError => e
    Rails.logger.warn(
      "[Migration] Could not enqueue RenameGoogleCategoryPlacesJob (#{e.class}: #{e.message}). " \
      "Start it later with: #{MANUAL_START}"
    )
  end

  # The old names were categories, not names; there is nothing to restore.
  def down; end
end
