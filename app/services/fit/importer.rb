# frozen_string_literal: true

require 'fit4ruby'

class Fit::Importer
  include Imports::Broadcaster
  include Imports::BulkInsertable
  include Imports::FileLoader
  include Imports::ActivityTypeMapping

  class ParseError < StandardError; end

  BATCH_SIZE = 1000

  attr_reader :import, :user_id, :file_path

  def initialize(import, user_id, file_path = nil)
    @import = import
    @user_id = user_id
    @file_path = file_path
  end

  def call
    path = resolve_file_path

    begin
      activity = Fit4Ruby.read(path)
    rescue StandardError => e
      raise ParseError, I18n.t('services.fit.importer.fit_parsing_error_message', message: e.message)
    end

    raise ParseError, I18n.t('services.fit.importer.no_activities_found_in_fit_file') unless activity

    points_data = []
    inserted_count = 0

    each_record(activity) do |record, activity_type|
      next if record.position_lat.nil? || record.position_long.nil?

      points_data << build_point(record, activity_type)

      next unless points_data.size >= BATCH_SIZE

      inserted_count += bulk_insert_points(points_data)
      broadcast_import_progress(import, inserted_count)
      points_data = []
    end

    if points_data.any?
      inserted_count += bulk_insert_points(points_data)
      broadcast_import_progress(import, inserted_count)
    end
  ensure
    cleanup_temp_file
  end

  private

  # Iterates all trackpoint records in the activity, yielding each with its activity type.
  #
  # FIT files from different sources use different structures:
  #   - Standard: sessions → laps → records
  #   - Garmin Connect exports: sessions have no laps; activity-level laps have no records;
  #     all records are stored flat on the activity object
  #
  # This method tries each structure in order so that Garmin Connect FIT files
  # (and any other flat-record variants) import correctly.
  def each_record(activity, &block)
    activity_type = map_activity_type(activity.sessions.first&.sport&.to_s)

    records_via_sessions = activity.sessions.flat_map { |s| s.laps.flat_map(&:records) }
    if records_via_sessions.any?
      activity.sessions.each do |session|
        type = map_activity_type(session.sport&.to_s)
        session.laps.each { |lap| lap.records.each { |r| block.call(r, type) } }
      end
      return
    end

    records_via_laps = activity.laps.flat_map(&:records)
    if records_via_laps.any?
      activity.laps.each { |lap| lap.records.each { |r| block.call(r, activity_type) } }
      return
    end

    activity.records.each { |r| block.call(r, activity_type) }
  end

  def build_point(record, activity_type)
    lat = record.position_lat
    lon = record.position_long

    motion_data = {}
    motion_data['activity_type'] = activity_type if activity_type

    altitude_value = extract_altitude(record)

    attrs = {
      lonlat: "POINT(#{lon} #{lat})",
      timestamp: record.timestamp.to_i,
      altitude: altitude_value,
      velocity: extract_speed(record),
      user_id: user_id,
      import_id: import.id,
      tracker_id: "import-#{import.id}",
      motion_data: motion_data,
      created_at: Time.current,
      updated_at: Time.current
    }
    attrs[:altitude_decimal] = altitude_value if Point.altitude_decimal_supported?
    attrs
  end

  def extract_speed(record)
    speed = if record.respond_to?(:enhanced_speed) && record.enhanced_speed
              record.enhanced_speed
            else
              record.speed
            end
    speed&.to_f&.round(1)
  end

  # Recent Garmin watches only write the enhanced_altitude field,
  # which fit4ruby exposes as enhanced_elevation.
  def extract_altitude(record)
    altitude = if record.respond_to?(:enhanced_elevation) && record.enhanced_elevation
                 record.enhanced_elevation
               else
                 record.altitude
               end
    altitude&.to_f
  end

  def importer_name
    'FIT'
  end
end
