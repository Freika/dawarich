# frozen_string_literal: true

class LoadTrinidadTobagoAndQatarRegions < ActiveRecord::Migration[8.1]
  ENQUEUED_KEY = 'trinidad_tobago_qatar_regions_rebuild_enqueued'
  MANUAL_START = 'Achievements::BulkCheckJob.perform_later(notify: false, rebuild: true)'

  # Commit the boundaries before any worker starts reading them.
  disable_ddl_transaction!

  def up
    return if Country.none? # Fresh installs load the catalog in db/seeds.rb.

    connection.transaction { Achievements::LoadRegions.new.call }
    enqueue_rebuild_once
  end

  # Do not discard earned progress or restore the obsolete Al Rayyan outline.
  def down; end

  private

  def enqueue_rebuild_once
    connection.transaction do
      connection.execute('SELECT pg_advisory_xact_lock(20261219190000)')
      metadata = connection.pool.internal_metadata
      next if metadata[ENQUEUED_KEY] == 'true'

      job = Achievements::BulkCheckJob.perform_later(notify: false, rebuild: true)
      raise 'queue rejected the job' unless job.try(:successfully_enqueued?)

      metadata[ENQUEUED_KEY] = 'true'
    end
  rescue NameError
    raise
  rescue StandardError => e
    Rails.logger.warn "[Migration] job=BulkCheckJob enqueued=false error=#{e.class} run_manually=#{MANUAL_START}"
  end
end
