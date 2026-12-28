# frozen_string_literal: true

# Processes individual time chunks in parallel for track generation
# Each job handles one time chunk independently using in-memory segmentation
class Tracks::TimeChunkProcessorJob < ApplicationJob
  include Tracks::Segmentation
  include Tracks::TrackBuilder

  queue_as :tracks

  def perform(user_id, session_id, chunk_data)
    @user = find_user_or_skip(user_id) || return

    @session_manager = Tracks::SessionManager.new(user_id, session_id)
    @chunk_data = chunk_data

    return unless session_exists?

    # No per-user lock here: chunks for the same user are deliberately allowed
    # to run concurrently (that's the whole point of ParallelGenerator's
    # fan-out). TrackBuilder locks and claims only orphan points, so overlapping
    # chunks cannot drain one another. The unique time-span index and rescue
    # paths also collapse racing inserts onto the winning track.
    tracks_created = process_chunk
    update_session_progress(tracks_created)
  rescue StandardError => e
    ExceptionReporter.call(e, "Failed to process time chunk for user #{user_id}")

    mark_session_failed(e.message)
  end

  private

  attr_reader :user, :session_manager, :chunk_data

  def session_exists?
    unless session_manager.session_exists?
      Rails.logger.warn "Session #{session_manager.session_id} not found for user #{user.id}, skipping chunk"
      return false
    end
    true
  end

  def process_chunk
    return 0 if chunk_data[:untracked_only] && !untracked_points_in_buffer?

    # Load points for the buffer range
    points = load_chunk_points
    return 0 if points.empty?

    @incoming_ids = if chunk_data[:untracked_only]
                      Array(session_manager.get_session_data&.dig('metadata', 'incoming_ids')).to_set
                    else
                      Set.new
                    end
    segment_chunk_points(points).sum { |segment| process_segment(segment) }
  end

  def process_segment(segment)
    singles, runs = untracked_runs(segment).partition(&:one?)
    if singles.any?
      context = singles.flatten.flat_map { |index| segment[[index - 1, 0].max..(index + 1)] }.uniq
      points = singles.flatten.map { |index| segment[index] }
      Tracks::OrphanPointAttacher.new(user, points, context, incoming_ids: @incoming_ids).call
    end

    runs.count do |indexes|
      create_track_from_points_array(segment[[indexes.first - 1, 0].max..(indexes.last + 1)])
    end
  end

  def load_chunk_points
    # A sibling import can enqueue a chunk covering this phone export while
    # extraction is still claiming its activities. Keep unrelated points eligible.
    phone_imports = user.imports.google_phone_takeout
    deferred = phone_imports.where(<<~SQL.squish, Import::EXTRACTION_STALE_AFTER.ago.iso8601)
      additional_data_extraction ->> 'generate_tracks' = 'true'
      AND COALESCE((additional_data_extraction ->> 'started_at')::timestamptz, updated_at AT TIME ZONE 'UTC') > ?
    SQL
    reserved = phone_imports.processing.or(deferred)

    # Preload sources so grouping by tracker_id takes one dimension query per chunk.
    user.points
        .not_anomaly
        .where('points.import_id IS NULL OR points.import_id NOT IN (?)', reserved.select(:id))
        .select(:id, :timestamp, :lonlat, :source_id, :tracker_id, :track_id, :motion_data, :velocity,
                :accuracy, :course, :course_accuracy)
        .where(timestamp: context_range)
        .order(:timestamp, :id)
        .preload(:source)
  end

  # Both an approach and a later departure can change the interpretation
  # of an overnight stay. Only the original buffer is eligible for writes.
  def context_range
    seconds = Tracks::StationaryStops.context_seconds(stop_thresholds)
    (buffer_range.begin - seconds)..(buffer_range.end + seconds)
  end

  def buffer_range
    chunk_data[:buffer_start_timestamp]..chunk_data[:buffer_end_timestamp]
  end

  def untracked_points_in_buffer?
    user.points
        .not_anomaly
        .where(track_id: nil)
        .where(timestamp: buffer_range)
        .exists?
  end

  def segment_chunk_points(points)
    buffer = buffer_range
    points.to_a
          .group_by { |p| p.tracker_id.to_s }
          .values
          .flat_map { |bucket| split_points_into_segments_geocoder(bucket) }
          .filter_map do |segment|
            route = segment.select { |point| buffer.cover?(point.timestamp) && !point.stationary_presence? }
            route if route.size >= 2
          end
  end

  def untracked_runs(segment)
    segment.each_index
           .chunk_while { |a, b| segment[a].track_id == segment[b].track_id }
           .select { |indexes| segment[indexes.first].track_id.nil? }
           .select { |indexes| segment_overlaps_chunk_range?(segment.values_at(indexes.first, indexes.last)) }
  end

  def segment_overlaps_chunk_range?(segment)
    return false if segment.empty?

    segment_start = segment.first.timestamp
    segment_end = segment.last.timestamp
    chunk_start = chunk_data[:start_timestamp]
    chunk_end = chunk_data[:end_timestamp]

    # Check if segment overlaps with the actual chunk range (not buffer)
    segment_start <= chunk_end && segment_end >= chunk_start
  end

  def create_track_from_points_array(points)
    return nil if points.size < 2

    begin
      # Calculate distance using Geocoder with validation
      distance = Point.calculate_distance_for_array_geocoder(points, :km)

      # Additional validation for the distance result
      if !distance.finite? || distance.negative?
        Rails.logger.error(
          "Invalid distance calculated (#{distance}) for #{points.size} points in chunk #{chunk_data[:chunk_id]}"
        )
        return nil
      end

      track = create_track_from_points(points, distance * 1000, orphan_only: true) # Convert km to meters

      unless track
        Rails.logger.warn "Failed to create track from #{points.size} points with distance #{distance.round(2)} km"
      end

      track
    rescue StandardError
      nil
    end
  end

  def update_session_progress(tracks_created)
    session_manager.increment_completed_chunks
    session_manager.increment_tracks_created(tracks_created) if tracks_created.positive?
  end

  def mark_session_failed(error_message)
    session_manager.mark_failed(error_message)
  end

  # Required by Tracks::Segmentation module
  def distance_threshold_meters
    @distance_threshold_meters ||= user.safe_settings.meters_between_routes.to_i
  end

  def time_threshold_minutes
    @time_threshold_minutes ||= user.safe_settings.minutes_between_routes.to_i
  end

  def stationary_radius_meters
    @stationary_radius_meters ||= Tracks::StationaryStops.radius_for(user)
  end

  def stop_thresholds
    @stop_thresholds ||= Tracks::StationaryStops.thresholds_for(user, time_threshold_minutes * 60)
  end

  def day_boundary
    @day_boundary ||= Tracks::DayBoundary.new(user)
  end
end
