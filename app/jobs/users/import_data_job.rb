# frozen_string_literal: true

class Users::ImportDataJob < ApplicationJob
  include Imports::Broadcaster

  queue_as :imports

  sidekiq_options retry: false

  def perform(import_id, retry_failed: false)
    user_id = Import.where(id: import_id).pick(:user_id)
    return unless user_id

    Users::DataLock.with_shared(user_id) do
      @import = claim_archive(import_id, user_id, retry_failed:)
      return unless import

      I18n.with_locale(import.user.locale) { process_import(import.user) }
    end
  end

  private

  attr_reader :import

  # DataLock allows concurrent readers. Only one delivery may start this archive.
  def claim_archive(import_id, user_id, retry_failed:)
    Import.transaction do
      status = retry_failed ? :failed : :created
      archive = Import.lock.find_by(id: import_id, user_id:, source: :user_data_archive, status:)
      next unless archive&.user

      archive.assign_attributes(status: :processing, error_message: nil)
      archive.save!(validate: false)
      archive
    end
  end

  def active_attempt
    Import.where(id: import.id, user_id: import.user_id, status: :processing,
                 processing_started_at: import.processing_started_at)
  end

  def process_import(user)
    broadcast_status_update
    stats = with_attempt_lock do
      import.file.open do |file|
        Users::ImportData.new(user, file.path).import! do |result|
          complete_archive(user, result)
        end
      end
    end
    return unless stats

    Rails.logger.info "Import completed successfully for user #{user.id}: #{stats}"
  rescue Users::ImportData::UnsupportedFormatError => e
    handle_import_failure(user, e)
  rescue StandardError => e
    handle_import_failure(user, e)
    ExceptionReporter.call(e, "Import job failed for user #{user.id}")
    raise
  ensure
    broadcast_status_update
  end

  def with_attempt_lock
    return yield if Users::DataLock.enabled?

    Import.transaction do
      yield if active_attempt.lock('FOR NO KEY UPDATE').pick(:id)
    end
  end

  def complete_archive(user, stats)
    user.lock!('FOR NO KEY UPDATE')
    user.update_columns(points_count: user.points.count)

    # Restored points retain their original import references. Set the counter
    # cache explicitly and never overwrite a deletion or a newer attempt.
    created = stats.fetch(:points_created)
    updated = active_attempt.update_all(status: :completed, processed: created, points_count: created,
                                        raw_points: stats.fetch(:raw_points), doubles: stats.fetch(:doubles),
                                        updated_at: Time.current)
    raise 'Archive import is no longer processing' if updated.zero?
  end

  def handle_import_failure(user, error)
    return if active_attempt.update_all(status: :failed, error_message: error.message, updated_at: Time.current).zero?

    ::Notifications::Create.new(
      user:,
      title: I18n.t('jobs.users.import_data_job.data_import_failed'),
      content: I18n.t('jobs.users.import_data_job.your_data_import_failed_with_error_message_please_check_the',
                      message: error.message),
      kind: :error
    ).call
  end
end
