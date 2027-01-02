# frozen_string_literal: true

require 'digest/sha1'
require 'nokogiri'

class Gpx::TrackImporter
  include Imports::Broadcaster
  include Imports::BulkInsertable
  include Imports::FileLoader

  BATCH_SIZE = 1000
  XML_BOMS = [
    "\xEF\xBB\xBF".b,
    "\xFE\xFF".b,
    "\xFF\xFE".b,
    "\x00\x00\xFE\xFF".b,
    "\xFF\xFE\x00\x00".b
  ].freeze

  attr_reader :import, :user_id, :file_path

  def initialize(import, user_id, file_path = nil)
    @import = import
    @user_id = user_id
    @file_path = file_path
    @unreadable_times = 0
    @inserted_count = 0
  end

  def call
    batch = []
    handler = each_trkpt do |point_hash, tracker_id|
      data = prepare_point(point_hash, tracker_id)
      next unless data

      batch << data
      next if batch.size < BATCH_SIZE

      flush(batch)
      batch = []
    end
    flush(batch) unless batch.empty?
    record_element_counts(handler)
  ensure
    cleanup_temp_file
  end

  private

  def each_trkpt(&block)
    path = resolve_file_path
    File.open(path, 'rb') do |io|
      seek_to_document_start(io)
      handler = TrkptStreamHandler.new(import.id, import.name, &block)
      Nokogiri::XML::SAX::Parser.new(handler).parse(io)
      handler.raise_if_fatal_error!
      handler
    end
  end

  def record_element_counts(handler)
    counts = {
      'waypoints_seen' => handler.waypoint_count,
      'trackpoints_seen' => handler.trackpoint_count,
      'route_points_seen' => handler.route_point_count,
      'parse_errors_seen' => handler.errors.size,
      'unreadable_times_skipped' => @unreadable_times
    }.select { |_, value| value.positive? }
    return if counts.empty?

    if handler.errors.any?
      Rails.logger.warn(
        "GPX import #{import.id} recovered from #{handler.errors.size} XML error(s): #{handler.errors.first}"
      )
    end

    import.update!(raw_data: (import.raw_data || {}).merge(counts))
  end

  def seek_to_document_start(io)
    prefix = io.read(256) || ''
    offset = XML_BOMS.any? { |bom| prefix.start_with?(bom) } ? 0 : prefix.index('<') || 0
    io.seek(offset)
  end

  def flush(batch)
    @inserted_count += bulk_insert_points(batch)
    broadcast_import_progress(import, @inserted_count)
  end

  def prepare_point(point, tracker_id)
    return if point['lat'].blank? || point['lon'].blank? || point['time'].blank?

    timestamp = parse_timestamp(point['time'])
    unless timestamp
      @unreadable_times += 1
      return
    end

    elevation = point['ele'].to_f

    attrs = {
      lonlat: "POINT(#{point['lon'].to_d} #{point['lat'].to_d})",
      altitude: elevation,
      timestamp: timestamp.utc.to_i,
      tracker_id: tracker_id,
      import_id: import.id,
      velocity: speed(point),
      course: course(point),
      user_id: user_id,
      created_at: Time.current,
      updated_at: Time.current
    }
    attrs[:altitude_decimal] = elevation if Point.altitude_decimal_supported?
    attrs
  end

  def importer_name
    'GPX'
  end

  def parse_timestamp(value)
    Time.zone.parse(value)
  rescue ArgumentError, TypeError
    nil
  end

  # GPX 1.0 and Dawarich's own export put these directly in <trkpt>, GPX 1.1 in <extensions>.
  def trkpt_value(point, name)
    extensions = point['extensions']
    extensions = {} unless extensions.is_a?(Hash)
    nested = extensions['TrackPointExtension']
    nested = {} unless nested.is_a?(Hash)

    [extensions[name], nested[name], point[name]].find { |value| value.is_a?(String) && value.present? }
  end

  def speed(point)
    trkpt_value(point, 'speed')&.to_f&.round(1)
  end

  def course(point)
    value = trkpt_value(point, 'course')&.to_f
    value if value&.between?(0, 360)
  end
end
