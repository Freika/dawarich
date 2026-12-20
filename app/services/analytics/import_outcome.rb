# frozen_string_literal: true

module Analytics
  # Records the result of an upload once its last file finishes:
  # import_succeeded when at least one file gave points for the map ('partial'
  # when some failed), import_failed otherwise. The event is stored in the job
  # that finishes the import and sent to Rybbit by its own job, so a closed tab
  # or an unreachable Rybbit loses nothing and fails nothing.
  #
  # import_failed carries only a category from CATEGORIES: never the file
  # name or the error message.
  class ImportOutcome
    ARCHIVE_ERRORS = {
      'Archive too large' => 'archive_too_large',
      'Too many files in archive' => 'too_many_files',
      Imports::ZipExtractor::NO_SUPPORTED_FILES => 'no_supported_files'
    }.freeze

    def initialize(import)
      @import = import
    end

    def call
      return if @import.demo? || !@import.user.analytics_tracked?
      return if imports.empty? || imports.any? { |import| import.created? || import.processing? }

      succeeded? ? record(:import_succeeded, result:) : record(:import_failed, category: failure_category)
    rescue StandardError => e
      ExceptionReporter.call(e, 'Failed to record the import outcome')
    end

    private

    def record(event, properties)
      recorded = AnalyticsEvent.record(
        user: @import.user, event:, dedup_key: "#{event}:#{upload_id}", upload_id:,
        properties: { upload_id: Upload.token(upload_id), **properties, files: imports.size }
      )
      Analytics::DeliverEventJob.perform_later(recorded.id) if recorded
    end

    def succeeded?
      eligible = imports.select { |file| file.completed? || file.partial_import? }
      eligible.any? && Point.where(import_id: eligible.map(&:id)).exists?
    end

    def result
      imports.all?(&:completed?) ? 'complete' : 'partial'
    end

    def failure_category
      failed = imports.find(&:failed?)
      return failed_category(failed) if failed

      imports.any? { |import| import.doubles.to_i.positive? } ? 'already_imported' : 'no_points'
    end

    def failed_category(import)
      message = import.error_message.to_s
      ARCHIVE_ERRORS.find { |prefix, _| message.start_with?(prefix) }&.last ||
        (import.failure_key == 'format_error' ? 'format_error' : 'processing_error')
    end

    def upload_id
      @upload_id ||= Upload.id_for(@import)
    end

    def imports
      @imports ||= @import.archive_import_id ? Upload.imports(@import.user_id, upload_id).to_a : [@import]
    end
  end
end
