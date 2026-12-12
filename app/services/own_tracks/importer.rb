# frozen_string_literal: true

class OwnTracks::Importer
  include Imports::Broadcaster
  include Imports::BulkInsertable
  include Imports::FileLoader

  BATCH_SIZE = 1000

  attr_reader :import, :user_id, :file_path

  def initialize(import, user_id, file_path = nil)
    @import = import
    @user_id = user_id
    @file_path = file_path
  end

  # Streams the file: each record is parsed, converted and inserted in batches
  # as it is read, so peak memory is one batch plus the file content rather than
  # the file plus every parsed record plus every converted attribute hash.
  #
  # A 512 MB .rec (the default parse limit) previously materialised three full
  # copies at once, which OOM-kills small hosts (a 4 GB Raspberry Pi runs the
  # app, Sidekiq and PostgreSQL in the same RAM).
  def call
    batch = []

    with_rec_stream do |stream|
      OwnTracks::RecParser.new(stream).each do |point|
        next unless point_valid?(point)

        attrs = OwnTracks::Params.new(point, include_raw_data: false).call
        next unless attrs

        batch << attrs.merge(
          import_id: import.id,
          user_id: user_id,
          created_at: Time.current,
          updated_at: Time.current
        )
        next if batch.size < BATCH_SIZE

        broadcast_import_progress(import, bulk_insert_points(batch))
        batch = []
      end
    end

    return if batch.empty?

    broadcast_import_progress(import, bulk_insert_points(batch))
  end

  private

  # Bounded read: stream the file line by line when it is on disk, instead of
  # File.read-ing the whole thing into one String. Falls back to the existing
  # in-memory loader (which enforces import_max_file_size_mb) for remote
  # storage, where there is no local path to stream from.
  def with_rec_stream
    if file_path && File.exist?(file_path)
      enforce_parse_limit!(File.size(file_path))
      File.open(file_path, 'rb') { |io| yield io }
    else
      yield load_file_content
    end
  end

  def on_bulk_insert_error(exception)
    ExceptionReporter.call(
      exception, "Failed to bulk insert OwnTracks points for user #{user_id}: #{exception.message}"
    )
  end

  def point_valid?(point)
    point['lat'].present? &&
      point['lon'].present? &&
      point['tst'].present?
  end
end
