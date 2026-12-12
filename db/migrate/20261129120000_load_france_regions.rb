# frozen_string_literal: true

class LoadFranceRegions < ActiveRecord::Migration[8.1]
  ENQUEUED_KEY = 'france_regions_rebuild_enqueued'
  MANUAL_START = "Achievements::BulkCheckJob.perform_later(notify: false, rebuild: true, revoke: ['country_fr'])"

  # France changes from a single country card to a grid of its regions. The
  # rebuild reads the new regions, so it must commit before the job is pushed
  # to Sidekiq; rebuilding everyone credits French visits recorded before.
  # A France award from the single-card era was earned with one region, so each
  # user's rebuild takes it back and awards it again only with every region. The
  # rebuild does that, not this migration: a worker still on the old release
  # would award the single card again right after a delete here.
  disable_ddl_transaction!

  def up
    Achievements::LoadRegions.new.call if Country.any?
    enqueue_rebuild_once
  end

  def down; end

  private

  def enqueue_rebuild_once
    connection.transaction do
      connection.execute('SELECT pg_advisory_xact_lock(20261129120000)')
      metadata = connection.pool.internal_metadata
      next if metadata[ENQUEUED_KEY] == 'true'

      job = Achievements::BulkCheckJob.perform_later(notify: false, rebuild: true, revoke: ['country_fr'])
      metadata[ENQUEUED_KEY] = 'true' if job.try(:successfully_enqueued?)
    end
  rescue NameError
    raise
  rescue StandardError => e
    Rails.logger.warn "[Migration] job=BulkCheckJob enqueued=false error=#{e.message} run_manually=#{MANUAL_START}"
  end
end
