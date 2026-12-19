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

  def call
    file_content = load_file_content
    parsed_data = OwnTracks::RecParser.new(file_content).call

    points_data = parsed_data.map do |point|
      next unless point_valid?(point)

      attrs = OwnTracks::Params.new(point, include_raw_data: false).call
      next unless attrs

      attrs.merge(
        import_id: import.id,
        user_id: user_id,
        created_at: Time.current,
        updated_at: Time.current
      )
    end

    inserted_count = 0
    points_data.compact.each_slice(BATCH_SIZE) do |batch|
      inserted_count += bulk_insert_points(batch)
      broadcast_import_progress(import, inserted_count)
    end
  end

  private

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
