# frozen_string_literal: true

# Lightweight track generator for near real-time track creation.
#
# This service is optimized for processing small batches of recent points
# (typically from the last few hours) rather than bulk historical data.
# It leverages the existing SQL-based segmentation in Track.get_segments_with_points
# for efficient point grouping and track creation.
#
# How it works:
# 1. Queries for untracked points within the lookback window (default: 6 hours)
# 2. Segments by the user's time threshold, ignoring distance as in bulk generation
# 3. Creates tracks using the TrackBuilder module
# 4. Optionally merges new tracks with recent preceding tracks
#
# The lookback window is intentionally short to keep this fast. The daily
# job revisits unassigned points that aged out during a long stop.
#
# Used by:
# - Tracks::RealtimeGenerationJob
#
class Tracks::IncrementalGenerator
  include Tracks::TrackBuilder

  LOOKBACK_HOURS = 6

  def initialize(user)
    @user = user
  end

  def call(incoming_ids: [])
    Tracks::PerUserLock.with_user_lock(user.id) do
      @window_end = Time.current.to_i
      protected_ids = user.shared_links.active.track.pluck(:resource_id).to_set
      incoming = incoming_ids.to_set
      breaks = Track.stationary_breaks(user.id, lookback_start, window_end, stop_thresholds, stop_radius_meters)
      context_start = lookback_start - time_threshold_minutes * 60
      breaks.reject! { |_, time, _| time < context_start }
      break_ids = breaks.filter_map(&:last).to_set
      @reconciler = Tracks::StopReconciler.new(user, lookback_start, window_end)
      @reconciler.call(break_ids)
      segments = fetch_untracked_segments(break_ids) do |singletons|
        singletons.each do |anchor_id, point_id, open_end|
          next if open_end && !incoming.include?(point_id)

          attach_endpoint(anchor_id, point_id, protected_ids)
        end
      end

      segments.each do |segment|
        next if segment[:points].size < 2

        track = create_track_from_points(
          segment[:points],
          segment[:pre_calculated_distance],
          tracker_id: segment[:tracker_id], orphan_only: true
        )

        merge_with_recent_track(track, protected_ids, breaks) if track
      end

      Tracks::HandoffSplitter.new(user).call(protected_ids:)
      detector = Tracks::BoundaryDetector.new(user, incoming_ids:)
      detector.resolve_cross_chunk_tracks(stop_breaks: breaks, stop_window: context_start..window_end)
    end
  end

  private

  attr_reader :user, :window_end

  def fetch_untracked_segments(break_ids, &on_boundaries)
    Track.get_segments_with_points(
      user.id,
      lookback_start,
      window_end,
      time_threshold_minutes,
      untracked_only: true,
      stop_break_ids: break_ids,
      &on_boundaries
    )
  end

  def attach_endpoint(anchor_id, point_id, protected_ids)
    points = user.points.where(id: [anchor_id, point_id]).index_by(&:id)
    anchor = points[anchor_id]
    point = points[point_id]
    return unless anchor&.track_id && point && point.track_id.nil?
    return if protected_ids.include?(anchor.track_id)

    track = user.tracks.find_by(id: anchor.track_id)
    return unless track && point.timestamp != anchor.timestamp

    edge = point.timestamp > anchor.timestamp ? track.end_at : track.start_at
    return unless edge.to_i == anchor.timestamp

    extend_endpoint(track, anchor, point)
  end

  def extend_endpoint(track, anchor, point)
    from, to = [anchor.timestamp, point.timestamp].minmax
    return if Tracks::HandoffSplitter.handoff_between?(user, track.tracker_id, Time.zone.at(from), Time.zone.at(to))

    Tracks::OrphanPointAttacher.new(user, [point], [anchor]).call
  end

  def lookback_start
    window_end - LOOKBACK_HOURS.hours.to_i
  end

  def time_threshold_minutes
    user.safe_settings.minutes_between_routes.to_i
  end

  def stop_thresholds
    @stop_thresholds ||= Tracks::StationaryStops.thresholds_for(user, time_threshold_minutes * 60)
  end

  def stop_radius_meters
    @stop_radius_meters ||= Tracks::StationaryStops.radius_for(user)
  end

  def merge_with_recent_track(new_track, protected_ids, breaks)
    if breaks.any? { |tracker, time, _| tracker == new_track.tracker_id && time == new_track.start_at.to_i }
      return end_preceding_track_at_arrival(new_track, protected_ids)
    end

    # Find a track that ended shortly before this one started
    # (within the time threshold, suggesting they're part of the same journey)
    preceding = user.tracks
                    .where(tracker_id: new_track.tracker_id)
                    .where('end_at < ?', new_track.start_at)
                    .where('end_at > ?', new_track.start_at - time_threshold_minutes.minutes)
                    .where.not(id: new_track.id)
                    .order(end_at: :desc)
                    .first

    return unless preceding
    return if protected_ids.include?(preceding.id)

    gap = (preceding.end_at.to_i + 1)..new_track.start_at.to_i
    return if breaks.any? { |tracker, time, _| tracker == new_track.tracker_id && gap.cover?(time) }
    return if Tracks::HandoffSplitter.handoff_between?(user, new_track.tracker_id, preceding.end_at,
                                                       new_track.start_at)

    Tracks::Merger.new(preceding, new_track).call
  end

  def end_preceding_track_at_arrival(departure_track, protected_ids)
    arrival = user.tracks.where(tracker_id: departure_track.tracker_id)
                  .where('end_at < ?', departure_track.start_at).order(end_at: :desc).first
    return unless arrival && arrival.start_at.to_i < lookback_start
    return if protected_ids.include?(arrival.id)

    dwell_ids = Tracks::StationaryStops.dwell_tail_point_ids(arrival, stop_thresholds, stop_radius_meters)
    if dwell_ids.any?
      @reconciler.release_suffix(arrival, dwell_ids)
    elsif arrival.end_at.to_i < lookback_start
      attach_earlier_arrival(arrival, departure_track)
    end
  end

  # After a long visit, the anchor may have aged out of the realtime
  # window. Recheck just the end of the arrival with its original context.
  def attach_earlier_arrival(arrival, departure)
    from = arrival.end_at.to_i
    # Match the departure check for nearby stops. For long stays we only
    # need the context around arrival, even when it was on a previous day.
    history = Tracks::StationaryStops.history_seconds(stop_thresholds)
    window_end = [departure.start_at.to_i, from + history].min + history
    segments = Track.segment_points_in_sql(user.id, from, window_end, time_threshold_minutes,
                                           stop_radius_meters:)
    tail = segments.find { |segment| segment[:tracker_id] == arrival.tracker_id && segment[:start_timestamp] == from }
    return unless tail && tail[:point_count] == 2 && tail[:end_timestamp] < departure.start_at.to_i

    anchor, point = user.points.where(id: tail[:point_ids]).order(:timestamp, :id).to_a
    return unless anchor&.track_id == arrival.id && point && point.track_id.nil?

    extend_endpoint(arrival, anchor, point)
  end
end
