# frozen_string_literal: true

class Tcx::Importer
  include Imports::Broadcaster
  include Imports::BulkInsertable
  include Imports::FileLoader
  include Imports::ActivityTypeMapping
  include Imports::XmlAmpersandEscaping

  BATCH_SIZE = 1000

  attr_reader :import, :user_id, :file_path

  def initialize(import, user_id, file_path = nil)
    @import = import
    @user_id = user_id
    @file_path = file_path
  end

  def call
    json = Hash.from_xml(xml_content)

    activities = Array.wrap(json.dig('TrainingCenterDatabase', 'Activities', 'Activity'))

    points_data = activities.flat_map { |activity| parse_activity(activity) }.compact

    inserted_count = 0
    points_data.each_slice(BATCH_SIZE) do |batch|
      inserted_count += bulk_insert_points(batch)
      broadcast_import_progress(import, inserted_count)
    end
  end

  private

  def xml_content
    escape_raw_ampersands(load_file_content)
  end

  def parse_activity(activity)
    return [] if activity.blank?

    sport = activity['Sport']
    tracker_id = tracker_id_for(activity) || "import-#{import.id}"
    laps = Array.wrap(activity['Lap'])

    laps.flat_map { |lap| parse_lap(lap, sport, tracker_id) }.compact
  end

  def parse_lap(lap, sport, tracker_id)
    tracks = Array.wrap(lap['Track'])

    tracks.flat_map { |track| parse_track(track, sport, tracker_id) }.compact
  end

  def parse_track(track, sport, tracker_id)
    trackpoints = Array.wrap(track['Trackpoint'])

    trackpoints.filter_map { |tp| prepare_point(tp, sport, tracker_id) }
  end

  def prepare_point(trackpoint, sport, tracker_id)
    position = trackpoint['Position']
    return if position.blank?

    lat = position['LatitudeDegrees']
    lon = position['LongitudeDegrees']
    time = trackpoint['Time']

    return if lat.blank? || lon.blank? || time.blank?

    altitude_value = trackpoint['AltitudeMeters']&.to_f

    attrs = {
      lonlat: "POINT(#{lon.to_d} #{lat.to_d})",
      altitude: altitude_value,
      timestamp: Time.zone.parse(time).to_i,
      velocity: extract_speed(trackpoint),
      import_id: import.id,
      user_id: user_id,
      motion_data: { 'activity_type' => map_activity_type(sport) }.compact,
      tracker_id: tracker_id,
      created_at: Time.current,
      updated_at: Time.current
    }
    attrs[:altitude_decimal] = altitude_value if Point.altitude_decimal_supported?
    attrs
  end

  def extract_speed(trackpoint)
    extensions = trackpoint['Extensions']
    return if extensions.blank?

    tpx = extensions['TPX']
    speed = tpx['Speed'] if tpx.is_a?(Hash)

    speed&.to_f&.round(1)
  end

  def tracker_id_for(activity)
    creator = activity['Creator']
    return unless creator.is_a?(Hash)

    name = creator['Name']
    name.is_a?(String) ? name.strip.presence : nil
  end

  def importer_name
    'TCX'
  end
end
