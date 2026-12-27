# frozen_string_literal: true

require 'zip'
require 'oj'

# Users::ImportData - Imports complete user data from exported archive
#
# This service processes a ZIP archive created by Users::ExportData and recreates
# the user's data with preserved relationships. It supports both v1 (legacy) and
# v2 (JSONL with monthly splitting) formats.
#
# Format Detection:
# - If manifest.json exists -> v2 format (JSONL with monthly files)
# - If data.json exists -> v1 format (legacy single JSON file)
#
# The import follows a specific order to handle foreign key dependencies:
# 1. Settings (applied directly to user)
# 2. Areas (standalone user data)
# 3. Places (referenced by visits)
# 4. Imports (including file attachments)
# 5. Exports (including file attachments)
# 6. Trips (standalone user data)
# 7. Stats (standalone user data)
# 8. Notifications (standalone user data)
# 9. Visits (references places)
# 10. Points (references imports, countries, visits)
#
# Files are restored to their original locations and properly attached to records.

class Users::ImportData
  class UnsupportedFormatError < StandardError; end

  STREAM_BATCH_SIZE = 5000
  STREAMED_SECTIONS = %w[places visits points].freeze
  MAX_ENTRY_SIZE = 10.gigabytes
  MAX_ENTRIES = 25_000
  MAX_TOTAL_SIZE = ENV.fetch('ZIP_MAX_EXTRACTED_SIZE', 2.gigabytes).to_i
  MAX_EXPANSION_RATIO = 200
  EXPANSION_ALLOWANCE = 16.megabytes
  MAX_MANIFEST_SIZE = 2.megabytes

  def initialize(user, archive_path)
    @user = user
    @archive_path = archive_path
    @import_stats = {
      settings_updated: false,
      areas_created: 0,
      places_created: 0,
      tags_created: 0,
      taggings_created: 0,
      imports_created: 0,
      exports_created: 0,
      trips_created: 0,
      notes_created: 0,
      stats_created: 0,
      digests_created: 0,
      notifications_created: 0,
      visits_created: 0,
      tracks_created: 0,
      points_created: 0,
      raw_points: 0,
      doubles: 0,
      raw_data_archives_created: 0,
      files_restored: 0
    }
  end

  def import
    import!
  rescue UnsupportedFormatError => e
    create_failure_notification(e)
    nil
  rescue StandardError => e
    ExceptionReporter.call(e, 'Data import failed')
    create_failure_notification(e)
    raise
  end

  # Callers managing an Import record handle failures and notifications themselves.
  # Persist their result in the same transaction as the restored data.
  def import!
    @import_directory = Rails.root.join('tmp', "import_#{user.id}_#{SecureRandom.hex(8)}")
    FileUtils.mkdir_p(@import_directory)

    restored = Revisions::ImportTransaction.call(user.id) do
      extract_archive
      process_archive_data
      yield import_stats if block_given?
      create_success_notification
      import_stats
    end
    # ActiveRecord::Rollback ends the transaction without raising to the caller.
    raise 'Archive restore rolled back' unless restored

    ActiveRecord.after_all_transactions_commit { filter_restored_anomalies }

    @import_stats
  ensure
    cleanup_temporary_files(@import_directory) if @import_directory&.exist?
  end

  private

  attr_reader :user, :archive_path, :import_stats

  def extract_archive
    Rails.logger.info "Extracting archive: #{archive_path}"

    # Count before rubyzip allocates an object for every directory entry.
    entries = Zip::File.count_entries(archive_path.to_s)
    raise "Too many entries in archive (max #{MAX_ENTRIES})" if entries > MAX_ENTRIES

    # Use the actual upload size, independent of the compressed sizes in the ZIP headers.
    expansion_limit = [File.size(archive_path) * MAX_EXPANSION_RATIO, EXPANSION_ALLOWANCE].max
    total_limit = [MAX_TOTAL_SIZE, expansion_limit].min
    total_error = if total_limit == MAX_TOTAL_SIZE
                    "Archive exceeds maximum total size (#{MAX_TOTAL_SIZE} bytes)"
                  else
                    "Archive exceeds maximum expansion ratio (#{MAX_EXPANSION_RATIO}x)"
                  end

    remaining = total_limit
    Zip::File.open(archive_path) do |zip_file|
      zip_file.each do |entry|
        next if entry.directory?

        sanitized_name = sanitize_zip_entry_name(entry.name)
        next if sanitized_name.nil?

        extraction_path = File.expand_path(File.join(@import_directory, sanitized_name))
        safe_import_dir = File.expand_path(@import_directory) + File::SEPARATOR
        unless extraction_path.start_with?(safe_import_dir) ||
               extraction_path == File.expand_path(@import_directory)
          Rails.logger.warn \
            "Skipping potentially malicious ZIP entry: #{entry.name} (would extract to #{extraction_path})"
          next
        end

        remaining -= extract_entry(entry, extraction_path, remaining, total_error)
      end
    end
  end

  def extract_entry(entry, path, remaining, total_error)
    entry_limit = MAX_ENTRY_SIZE
    entry_limit = [entry_limit, MAX_MANIFEST_SIZE].min if path.casecmp?(@import_directory.join('manifest.json').to_s)
    limit = [entry_limit, remaining].min
    error = limit == entry_limit ? "Archive entry #{entry.name} exceeds maximum allowed size" : total_error
    raise error if entry.size > limit

    FileUtils.mkdir_p(File.dirname(path))
    entry.get_input_stream do |input|
      File.open(path, 'wb') do |output|
        # Enforce both budgets on actual output, including when the declared size is understated.
        written = IO.copy_stream(input, output, limit)
        raise error if input.read(1)

        return written
      end
    end
  end

  def sanitize_zip_entry_name(entry_name)
    sanitized = entry_name.gsub(%r{^[/\\]+}, '')

    if sanitized.include?('..') || sanitized.start_with?('/') || sanitized.start_with?('\\')
      Rails.logger.warn "Rejecting potentially malicious ZIP entry name: #{entry_name}"
      return nil
    end

    if Pathname.new(sanitized).absolute?
      Rails.logger.warn "Rejecting absolute path in ZIP entry: #{entry_name}"
      return nil
    end

    sanitized
  end

  def process_archive_data
    Rails.logger.info "Starting data import for user #{user.id}"

    format_version = detect_format_version
    Rails.logger.info "Detected archive format version: #{format_version}"

    handler = create_handler(format_version)
    handler.process

    expected_counts = handler.expected_counts
    validate_import_completeness(expected_counts) if expected_counts.present?
  end

  # The archive carries no `anomaly` column, so every restored point arrives
  # unflagged no matter what the source instance had already filtered out.
  # Recompute instead of importing the flags: it also covers archives written
  # before a filtering improvement shipped. Honours the user's own
  # gps_filtering_enabled setting, which was restored moments ago.
  #
  # Runs AFTER the import transaction commits. Inside it, a database error here
  # would leave the transaction aborted, and the next statement — the success
  # notification — would fail with PG::InFailedSqlTransaction, discarding an
  # otherwise complete restore over a filtering problem.
  def filter_restored_anomalies
    min_timestamp, max_timestamp = user.points.pick(
      Arel.sql('MIN(timestamp)'), Arel.sql('MAX(timestamp)')
    )
    return if min_timestamp.nil?

    # Leading :: is required — Users::ImportData::Points is the points handler
    # and would otherwise shadow the top-level Points namespace.
    flagged = ::Points::AnomalyFilter.new(user.id, min_timestamp, max_timestamp).call
    Rails.logger.info "Flagged #{flagged} anomalous points after restore for user #{user.id}"
  rescue StandardError => e
    # A filtering failure must not discard an otherwise complete restore.
    ExceptionReporter.call(e, 'Anomaly filtering failed after data import')
  end

  def detect_format_version
    manifest_path = @import_directory.join('manifest.json')
    data_json_path = @import_directory.join('data.json')

    if File.exist?(manifest_path)
      begin
        manifest = JSON.parse(File.read(manifest_path))
        manifest['format_version'] || 2
      rescue JSON::ParserError
        Rails.logger.warn 'Failed to parse manifest.json, falling back to v2'
        2
      end
    elsif File.exist?(data_json_path)
      1 # Legacy format
    else
      raise UnsupportedFormatError, I18n.t('services.users.import_data.unknown_export_format')
    end
  end

  def create_handler(format_version)
    case format_version
    when 1
      Users::ImportData::V1Handler.new(user, @import_directory, @import_stats)
    when 2
      Users::ImportData::V2Handler.new(user, @import_directory, @import_stats)
    else
      raise UnsupportedFormatError,
            I18n.t('services.users.import_data.unsupported_format_version', version: format_version)
    end
  end

  def cleanup_temporary_files(import_directory)
    return unless File.directory?(import_directory)

    Rails.logger.info "Cleaning up temporary import directory: #{import_directory}"
    FileUtils.rm_rf(import_directory)
  rescue StandardError => e
    ExceptionReporter.call(e, 'Failed to cleanup temporary files')
  end

  def create_success_notification
    places_created = @import_stats[:places_created] + @import_stats[:areas_created]
    summary = "#{@import_stats[:points_created]} points, " \
      "#{@import_stats[:visits_created]} visits, " \
      "#{places_created} places, " \
      "#{@import_stats[:trips_created]} trips, " \
      "#{@import_stats[:tags_created]} tags, " \
      "#{@import_stats[:tracks_created]} tracks, " \
      "#{@import_stats[:digests_created]} digests, " \
      "#{@import_stats[:imports_created]} imports, " \
      "#{@import_stats[:exports_created]} exports, " \
      "#{@import_stats[:stats_created]} stats, " \
      "#{@import_stats[:files_restored]} files restored, " \
      "#{@import_stats[:notifications_created]} notifications"

    I18n.with_locale(user.locale) do
      ::Notifications::Create.new(
        user: user,
        title: I18n.t('services.users.import_data.data_import_completed'),
        content: I18n.t('services.users.import_data.your_data_has_been_imported_successfully_summary',
                        summary: summary),
        kind: :info
      ).call
    end
  end

  def create_failure_notification(error)
    I18n.with_locale(user.locale) do
      ::Notifications::Create.new(
        user: user,
        title: I18n.t('services.users.import_data.data_import_failed'),
        content: I18n.t('services.users.import_data.your_data_import_failed_with_error_message_please_check_the',
                        message: error.message),
        kind: :error
      ).call
    end
  end

  def validate_import_completeness(expected_counts)
    Rails.logger.info 'Validating import completeness...'

    discrepancies = []

    expected_counts.each do |entity, expected_count|
      actual_count = @import_stats[:"#{entity}_created"] || 0

      next unless actual_count < expected_count

      missing = expected_count - actual_count
      discrepancy = "#{entity}: expected #{expected_count}, got #{actual_count} (#{missing} missing)"
      discrepancies << discrepancy
      Rails.logger.warn "Import discrepancy - #{discrepancy}"
    end

    if discrepancies.any?
      Rails.logger.warn "Import completed with discrepancies: #{discrepancies.join(', ')}"
    else
      Rails.logger.info 'Import validation successful - all entities imported correctly'
    end
  end
end
