# frozen_string_literal: true

class StaleJobsRecoveryJob < ApplicationJob
  include Imports::Broadcaster

  queue_as :exports
  sidekiq_options retry: false

  EXPORT_TIMEOUT = 2.hours
  IMPORT_TIMEOUT = 6.hours

  def perform
    recover_stale_exports
    recover_stale_imports
  end

  private

  def recover_stale_exports
    Export.processing.where(processing_started_at: ...EXPORT_TIMEOUT.ago).find_each do |export|
      I18n.with_locale(export.user.locale) do
        error_message = I18n.t('jobs.stale_jobs_recovery_job.export_timed_out_after_being_stuck_in_processing')
        export.update!(status: :failed, error_message: error_message)

        Notifications::Create.new(
          user: export.user,
          kind: :error,
          title: I18n.t('jobs.stale_jobs_recovery_job.export_failed'),
          content: I18n.t('jobs.stale_jobs_recovery_job.export_name_was_stuck_in_processing_and_has_been_marked',
                          name: export.name),
          action_path: Notifications.paths.exports_path
        ).call
      end
    rescue StandardError => e
      Rails.logger.error("Failed to recover stale export #{export.id}: #{e.message}")
    end
  end

  def recover_stale_imports
    Import.processing.where(processing_started_at: ...IMPORT_TIMEOUT.ago).find_each do |import|
      if import.user_data_archive?
        Users::DataLock.with_exclusive(import.user_id) { fail_stale_import(import) }
      else
        fail_stale_import(import)
      end
    rescue Users::DataLock::Busy
      next
    rescue StandardError => e
      Rails.logger.error("Failed to recover stale import #{import.id}: #{e.message}")
    end
  end

  def fail_stale_import(import)
    I18n.with_locale(import.user.locale) do
      error_message = I18n.t('jobs.stale_jobs_recovery_job.import_timed_out_after_being_stuck_in_processing')
      attempt = Import.processing.where(id: import.id, user_id: import.user_id,
                                        processing_started_at: import.processing_started_at)
      updated = Import.transaction do
        next unless attempt.lock('FOR UPDATE SKIP LOCKED').pick(:id)

        attempt.update_all(status: :failed, error_message:, updated_at: Time.current)
      end
      return unless updated&.positive?

      broadcast_status_update(import) if import.user_data_archive?
      Notifications::Create.new(
        user: import.user,
        kind: :error,
        title: I18n.t('jobs.stale_jobs_recovery_job.import_failed'),
        content: I18n.t('jobs.stale_jobs_recovery_job.import_name_was_stuck_in_processing_and_has_been_marked',
                        name: import.name),
        action_path: Notifications.paths.imports_path
      ).call
    end
  end
end
