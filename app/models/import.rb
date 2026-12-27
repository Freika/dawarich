# frozen_string_literal: true

class Import < ApplicationRecord
  ELEMENT_COUNT_KEYS = %w[waypoints_seen trackpoints_seen route_points_seen].freeze

  belongs_to :user
  has_many :points, dependent: :destroy
  has_many :extracted_visits, class_name: 'Visit', dependent: :nullify
  has_many :extracted_places, class_name: 'Place', dependent: :nullify
  has_many :extracted_tracks, class_name: 'Track', dependent: :nullify

  has_one_attached :file
  has_one_attached :prepared_download

  # Flag to skip background processing during user data import
  attr_accessor :skip_background_processing

  before_save :resolve_additional_data_extraction_availability

  after_commit -> { Import::ProcessJob.perform_later(id) unless skip_background_processing }, on: :create
  after_commit :remove_attached_file, on: :destroy
  before_commit :recalculate_stats, on: :destroy, if: -> { !demo && points.exists? }

  before_save :set_processing_started_at, if: :status_changed_to_processing?

  validates :name, presence: true, uniqueness: { scope: :user_id }
  validate :file_size_within_limit, if: -> { user.legacy_trial? && !demo }
  validate :import_count_within_limit, if: -> { user.legacy_trial? && !demo }

  enum :status, { created: 0, processing: 1, completed: 2, failed: 3, deleting: 4 }

  enum :source, {
    google_semantic_history: 0, owntracks: 1, google_records: 2,
    google_phone_takeout: 3, gpx: 4, immich_api: 5, geojson: 6, photoprism_api: 7,
    user_data_archive: 8, kml: 9,
    csv: 10, tcx: 11, fit: 12, polarsteps: 13, google_photos: 14,
    mobile_photo_library: 15, swarm: 16
  }, allow_nil: true

  enum :additional_data_extraction_status, {
    not_attempted: 0,
    pending: 1,
    running: 2,
    completed: 3,
    failed: 4,
    unsupported: 5
  }, prefix: :additional_data_extraction

  after_update_commit :enqueue_reverse_geocoding, if: -> { saved_change_to_status? && completed? }
  after_commit :enqueue_additional_data_extraction, on: :update,
               if: :should_enqueue_additional_data_extraction?

  # Bulk writes bypass the association counter. Older completed imports
  # can therefore have zero (or negative) points_count despite stored rows.
  # Resolve mismatches in one query per page, including after point deletion.
  def self.load_stored_counts(records)
    mismatches = records.select { |record| record.completed? && record.points_count != record.processed }
    return if mismatches.empty?

    counts = Point.where(import_id: mismatches.map(&:id)).group(:import_id).count
    mismatches.each { |record| record.stored_count = counts.fetch(record.id, 0) }
  end

  attr_writer :stored_count

  def stored_count
    @stored_count || processed
  end

  def refresh_points_count!
    # Archive totals span multiple restored imports and points with no import_id.
    return if user_data_archive?

    count = points.count
    update_columns(processed: count, points_count: count)
  end

  def self.unique_name(original_name)
    return original_name unless exists?(name: original_name)

    extension = File.extname(original_name)
    "#{File.basename(original_name, extension)}_#{Time.current.strftime('%Y%m%d_%H%M%S')}#{extension}"
  end

  def process!
    if user_data_archive?
      process_user_data_archive!
    else
      Imports::Create.new(user, self).call
    end
  end

  def process_user_data_archive!
    Users::ImportDataJob.perform_later(id) if created?
  end

  def years_and_months_tracked
    quoted_tz = ActiveRecord::Base.connection.quote(user.timezone_iana)
    points
      .select(Arel.sql(
                "DISTINCT EXTRACT(YEAR FROM TO_TIMESTAMP(timestamp) AT TIME ZONE #{quoted_tz})::integer AS year, \
                 EXTRACT(MONTH FROM TO_TIMESTAMP(timestamp) AT TIME ZONE #{quoted_tz})::integer AS month"
              ))
      .map { |row| [row[:year], row[:month]] }
  end

  def migrate_to_new_storage
    return if file.attached? || !legacy_json_payload?

    file.attach(io: StringIO.new(JSON.generate(raw_data)), filename: File.basename(name),
                content_type: 'application/json')
  end

  def additional_data_extraction_supported?
    EnhancedImport::Translator.supported?(source)
  end

  def additional_data_extraction_unavailable?
    !additional_data_extraction_supported?
  end

  def gpx_without_waypoints?
    return false unless gpx?

    counts = raw_data || {}
    return false unless ELEMENT_COUNT_KEYS.any? { |key| counts.key?(key) }

    counts['waypoints_seen'].to_i.zero?
  end

  def resolved_additional_data_extraction_status
    return 'not_attempted' if additional_data_extraction_unsupported? && additional_data_extraction_supported?

    additional_data_extraction_status
  end

  def extraction_counts
    additional_data_extraction.fetch('counts', {}).transform_keys(&:to_sym)
  end

  # Portable identity shared by source files and source-scoped export metadata.
  def backup_reference
    as_json(only: %w[name source]).merge('created_at' => created_at.iso8601(6))
  end

  CSV_BATCH_ERROR = 'CSV batch processing failed'

  def csv_batch_error?
    failed? && csv? && error_message == CSV_BATCH_ERROR
  end

  def partial_import?
    csv_batch_error? && processed.to_i.positive?
  end

  def failure_key
    error_message.to_s.match?(/detect.*format|unsupported|parse|json/i) ? 'format_error' : 'failed_reason'
  end

  def failure_summary
    if csv_batch_error?
      batches = has_attribute?(:failed_batches) ? self[:failed_batches] : raw_data&.fetch('failed_batches', nil)
      return I18n.t('ux_p2.import.csv_batch_error', saved: processed.to_i, batches:)
    end

    I18n.t("ux_p2.import.#{failure_key}")
  end

  # The list has no reference beside it, so a generic failure points to the
  # import page instead; a format error reads the same everywhere.
  def failure_summary_in_list
    return failure_summary if csv_batch_error?

    I18n.t("ux_p2.import.#{failure_key == 'failed_reason' ? 'failed_reason_in_list' : failure_key}")
  end

  def extraction_error_message
    additional_data_extraction['error_message']
  end

  # Sidekiq loses in-flight jobs on SIGKILL, so an extraction that never
  # reported back stops counting as running after this window.
  EXTRACTION_STALE_AFTER = 6.hours

  def extraction_in_flight?
    additional_data_extraction_pending? || additional_data_extraction_running?
  end

  def extraction_stalled?
    return false unless extraction_in_flight?

    started_at = additional_data_extraction['started_at']
    return false if started_at.blank?

    Time.zone.parse(started_at.to_s) <= EXTRACTION_STALE_AFTER.ago
  rescue ArgumentError, TypeError
    false
  end

  # Two rapid submissions both pass the extraction policy before either
  # writes; the compare-and-swap lets exactly one of them move the status
  # to pending and enqueue the job.
  def claim_additional_data_extraction!(payload)
    self.class.where(id: id, additional_data_extraction_status: additional_data_extraction_status)
        .update_all(
          additional_data_extraction_status: self.class.additional_data_extraction_statuses[:pending],
          additional_data_extraction: payload
        ).positive?
  end

  private

  # Pre-Active Storage imports stored parsed JSON here. Modern rows use the
  # column for counters and bookkeeping. A string is never a server file path.
  def legacy_json_payload?
    return true if google_phone_takeout? && raw_data.is_a?(Array)
    return false unless raw_data.is_a?(Hash)

    case source
    when 'geojson' then raw_data['type'] == 'FeatureCollection' && raw_data['features'].is_a?(Array)
    when 'google_records' then raw_data['locations'].is_a?(Array)
    when 'google_semantic_history' then raw_data['timelineObjects'].is_a?(Array)
    when 'google_phone_takeout' then raw_data['semanticSegments'].is_a?(Array) || raw_data['rawSignals'].is_a?(Array)
    else false
    end
  end

  def set_processing_started_at
    self.processing_started_at = Time.current
  end

  def status_changed_to_processing?
    status_changed? && processing?
  end

  def remove_attached_file
    file.purge_later
  end

  def file_size_within_limit
    return unless file.attached?

    return unless file.blob.byte_size > 11.megabytes

    errors.add(:file, I18n.t('models.import.is_too_large_trial_users_can_only_upload_files_up'))
  end

  def import_count_within_limit
    return unless new_record?

    existing_imports_count = user.imports.where(demo: false).count
    return unless existing_imports_count >= 5

    errors.add(:base, I18n.t('models.import.trial_users_can_only_create_up_to_5_imports_please'))
  end

  def recalculate_stats
    years_and_months_tracked.each do |year, month|
      Stats::CalculatingJob.perform_later(user.id, year, month)
    end
  end

  # Uploads are created before their source is detected, so availability has to
  # settle in both directions: only the two "nothing has happened yet" states
  # are ever rewritten, never a finished or in-flight extraction.
  def resolve_additional_data_extraction_availability
    if additional_data_extraction_supported?
      return unless additional_data_extraction_unsupported?

      self.additional_data_extraction_status = :not_attempted
    else
      return unless additional_data_extraction_not_attempted?

      self.additional_data_extraction_status = :unsupported
    end
  end

  def enqueue_reverse_geocoding
    return if skip_background_processing || user_data_archive?
    return unless DawarichSettings.store_geodata?

    Points::BackfillReverseGeocodingJob.perform_later(import_id: id)
  rescue StandardError => e
    # The nightly sweep will pick these points up even if Redis is unavailable.
    ExceptionReporter.call(e, 'Could not schedule reverse geocoding for a completed import')
  end

  def should_enqueue_additional_data_extraction?
    return false unless saved_change_to_status? && completed?
    return false unless additional_data_extraction_supported?
    return false unless additional_data_extraction_not_attempted?
    return false if gpx_without_waypoints?

    true
  end

  def enqueue_additional_data_extraction
    update_columns(
      additional_data_extraction_status: Import.additional_data_extraction_statuses[:pending],
      additional_data_extraction: additional_data_extraction.merge('started_at' => Time.current.iso8601)
    )
    EnhancedImport::ExtractJob.perform_later(id)
  end
end
