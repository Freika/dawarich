# frozen_string_literal: true

# Service to detect and resolve tracks that span across multiple time chunks
# Handles merging partial tracks and cleaning up duplicates from parallel processing
class Tracks::BoundaryDetector
  include Tracks::Segmentation
  include Tracks::TrackBuilder

  ORPHAN_REABSORPTION_FRESHNESS_BUFFER = 60.seconds
  ORPHAN_REABSORPTION_LOOKBACK = 6.hours

  # Distance ceiling for the same-tracker_id connection path. Two tracks from
  # one physical device that overlap in time should normally be merged, but a
  # gap larger than this implies a GPS jump or genuine teleport (plane hop) —
  # don't auto-stitch them into one continuous track.
  SAME_TRACKER_MAX_GAP_METERS = 5_000

  ADJACENCY_QUERY_BATCH_SIZE = 25

  attr_reader :user, :orphan_range, :created_since, :incoming_ids

  # created_since: a generation on a busy queue can have built its first tracks hours ago.
  def initialize(user, orphan_range: nil, created_since: 1.hour.ago, incoming_ids: [])
    @user = user
    @incoming_ids = incoming_ids.to_set
    @orphan_range = orphan_range
    @created_since = created_since
  end

  def resolve_cross_chunk_tracks(stop_breaks: nil, stop_window: nil, recheck_range: nil)
    @recheck_range = recheck_range
    @stop_window = stop_window
    @realtime_stops = stop_times(stop_breaks) if stop_breaks
    @daily_stops = {}
    boundary_candidates = find_boundary_track_candidates

    resolved_count = 0
    boundary_candidates.each do |group|
      resolved_count += 1 if merge_boundary_tracks(group)
    end

    resolved_count + reabsorb_orphan_points
  end

  def reabsorb_orphan_points
    recent = []
    if incoming_ids.any? || untracked_points_in_lookback?
      recent = user.tracks.where('end_at >= ?', ORPHAN_REABSORPTION_LOOKBACK.ago)
    end

    (recent.to_a + tracks_spanning_orphans_in_range).uniq(&:id).sum { |track| absorb_orphans_into(track) }
  end

  private

  def untracked_points_in_lookback?
    user.points
        .where(track_id: nil)
        .where('anomaly IS NOT TRUE')
        .where('timestamp >= ?', ORPHAN_REABSORPTION_LOOKBACK.ago.to_i)
        .where(created_at: ...ORPHAN_REABSORPTION_FRESHNESS_BUFFER.ago)
        .exists?
  end

  def tracks_spanning_orphans_in_range
    return [] unless orphan_range

    user.tracks
        .where('start_at <= ? AND end_at >= ?', Time.zone.at(orphan_range.last), Time.zone.at(orphan_range.first))
        .where(<<~SQL.squish, orphan_range.first, orphan_range.last, ORPHAN_REABSORPTION_FRESHNESS_BUFFER.ago).to_a
          EXISTS (
            SELECT 1 FROM points
            WHERE points.user_id = tracks.user_id
              AND points.track_id IS NULL
              AND points.anomaly IS NOT TRUE
              AND points.timestamp BETWEEN ? AND ?
              AND points.created_at < ?
              AND points.timestamp BETWEEN EXTRACT(EPOCH FROM tracks.start_at)::bigint
                                       AND EXTRACT(EPOCH FROM tracks.end_at)::bigint
              AND COALESCE(points.tracker_id, '') = COALESCE(tracks.tracker_id, '')
          )
        SQL
  end

  def absorb_orphans_into(track)
    orphan_ids = orphan_point_ids_for(track)
    return 0 if orphan_ids.empty?

    track.with_lock(requires_new: true) do
      points = user.points.where(id: orphan_ids, track_id: nil).order(:id).lock.to_a
      points.select! { |point| incoming_ids.include?(point.id) } if track.shared_links.active.exists?
      next 0 if points.empty?

      Tracks::TrackExtender.new(user, track).extend_with(points)
      points.size
    end
  rescue ActiveRecord::StaleObjectError
    Rails.logger.warn(
      'event=tracks.reabsorb_orphan_points_failed reason=stale_track ' \
      "user_id=#{user.id} track_id=#{track.id}"
    )
    0
  rescue ActiveRecord::RecordNotUnique
    Rails.logger.warn(
      'event=tracks.reabsorb_orphan_points_failed reason=unique_violation ' \
      "user_id=#{user.id} track_id=#{track.id} orphan_ids=#{orphan_ids.join(',')}"
    )
    0
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.warn(
      'event=tracks.reabsorb_orphan_points_failed reason=invalid ' \
      "user_id=#{user.id} track_id=#{track.id} orphan_ids=#{orphan_ids.join(',')} " \
      "error=#{e.message}"
    )
    0
  rescue StandardError => e
    ExceptionReporter.call(e, "Failed to reabsorb orphan points into track #{track.id} for user #{user.id}")
    0
  end

  def orphan_point_ids_for(track)
    cutoff = ORPHAN_REABSORPTION_FRESHNESS_BUFFER.ago
    Point.where(user_id: user.id)
         .where('COALESCE(tracker_id, ?) = COALESCE(?, ?)', '', track.tracker_id, '')
         .where(track_id: nil)
         .where('anomaly IS NOT TRUE')
         .where(timestamp: track.start_at.to_i..track.end_at.to_i)
         .where('points.created_at < ? OR points.id IN (?)', cutoff, incoming_ids.to_a)
         .where('ST_DWithin(points.lonlat::geography, (SELECT original_path FROM tracks WHERE id = ?)::geography, ?)',
                track.id, SAME_TRACKER_MAX_GAP_METERS)
         .pluck(:id)
  end

  def find_boundary_track_candidates
    recent = user.tracks.where('created_at > ?', created_since)
    if @recheck_range
      # A provisional stop can disappear once the next part of the walk
      # arrives. Revisit both sides even when no new track was needed.
      recent = recent.or(user.tracks.where(created_at: @recheck_range, start_at: @recheck_range))
    end
    recent_tracks = recent.order(:start_at).to_a

    return [] if recent_tracks.empty?

    candidate_tracks = (recent_tracks + adjacent_existing_tracks(recent_tracks))
                       .uniq
                       .sort_by(&:start_at)

    potential_groups = []
    starts = candidate_tracks.map { |track| track.start_at.to_i }
    longest = candidate_tracks.map { |track| track.end_at.to_i - track.start_at.to_i }.max

    candidate_tracks.each do |track|
      connected_tracks = find_connected_tracks(track, tracks_around(track, candidate_tracks, starts, longest))

      next unless connected_tracks.any?

      existing_group = potential_groups.find { |group| group.include?(track) }

      if existing_group
        existing_group.concat(connected_tracks).uniq!
      else
        potential_groups << ([track] + connected_tracks).uniq
      end
    end

    potential_groups.select { |group| valid_boundary_group?(group) }
  end

  # The tracks near enough in time to connect, so a long generation compares neighbours only.
  def tracks_around(track, sorted_tracks, starts, longest)
    window = adjacency_window.to_i
    from = starts.bsearch_index { |start| start >= track.start_at.to_i - longest - window }
    to = starts.bsearch_index { |start| start > track.end_at.to_i + window } || starts.size

    sorted_tracks[from...to]
  end

  def adjacent_existing_tracks(recent_tracks)
    return [] if recent_tracks.empty?

    recent_ids = recent_tracks.map(&:id).to_set
    tracker_ids = recent_tracks.map(&:tracker_id).uniq

    recent_tracks
      .each_slice(ADJACENCY_QUERY_BATCH_SIZE)
      .flat_map { |slice| adjacent_tracks_for_slice(slice, tracker_ids) }
      .uniq(&:id)
      .reject { |track| recent_ids.include?(track.id) }
  end

  def adjacent_tracks_for_slice(slice, tracker_ids)
    window = adjacency_window

    conditions = slice.flat_map do |track|
      [
        ['end_at BETWEEN ? AND ?', track.start_at - window, track.start_at],
        ['start_at BETWEEN ? AND ?', track.end_at, track.end_at + window],
        ['start_at <= ? AND end_at >= ?', track.end_at, track.start_at]
      ]
    end

    sql = conditions.map(&:first).join(' OR ')
    bindings = conditions.flat_map { |c| c[1..] }

    user.tracks
        .where(tracker_id: tracker_ids)
        .where(sql, *bindings)
        .to_a
  end

  # Time gap that still counts as "adjacent" for boundary merging. It matches
  # the gap Tracks::Segmentation splits on, so a track cut at a chunk boundary
  # is rejoined exactly when continuous data would have kept it whole.
  def adjacency_window
    time_threshold_minutes.minutes
  end

  # Find tracks that might be connected to the given track
  def find_connected_tracks(track, all_tracks)
    connected = []
    track_end_time = track.end_at.to_i
    track_start_time = track.start_at.to_i

    time_window = adjacency_window.to_i

    all_tracks.each do |candidate|
      next if candidate.id == track.id
      next if candidate.tracker_id != track.tracker_id

      candidate_start = candidate.start_at.to_i
      candidate_end = candidate.end_at.to_i

      ranges_overlap = candidate_start <= track_end_time && candidate_end >= track_start_time
      next unless ranges_overlap ||
                  (candidate_start - track_end_time).abs <= time_window ||
                  (track_start_time - candidate_end).abs <= time_window
      next if !ranges_overlap && separated_by_stationary_stop?(track, candidate)
      next if !ranges_overlap && separated_by_handoff?(track, candidate)
      next if day_boundary.crosses?([track_start_time, candidate_start].min, [track_end_time, candidate_end].max)

      contained = (candidate_start <= track_start_time && candidate_end >= track_end_time) ||
                  (track_start_time <= candidate_start && track_end_time >= candidate_end)
      joined = contained && paths_near?(track, candidate)
      connected << candidate if joined || tracks_spatially_connected?(track, candidate)
    end

    connected
  end

  def paths_near?(track, candidate)
    user.tracks.where(id: track.id)
        .where('ST_DWithin(original_path::geography, (SELECT original_path FROM tracks WHERE id = ?)::geography, ?)',
               candidate.id, SAME_TRACKER_MAX_GAP_METERS)
        .exists?
  end

  def separated_by_stationary_stop?(track, candidate)
    earlier, later = [track, candidate].sort_by(&:start_at)

    from = earlier.end_at.to_i
    to = later.start_at.to_i
    stops = if @stop_window&.cover?(from) && @stop_window.cover?(to)
              @realtime_stops
            else
              stops_for_day(from)
            end
    first = stops[track.tracker_id]&.bsearch { |time| time > from }
    first && first <= to
  end

  # Adjacent pairs in a rebuild share the same day of stop evidence.
  # Include the longest possible gap and its lookahead past midnight.
  def stops_for_day(timestamp)
    day = timestamp.div(86_400) * 86_400
    @daily_stops ||= {}
    @daily_stops[day] ||= begin
      last = day + 86_400 + time_threshold_minutes * 60 + Tracks::StationaryStops.context_seconds(stop_thresholds)
      stop_times(Track.stationary_breaks(user.id, day, last, stop_thresholds, stationary_radius_meters))
    end
  end

  def stop_times(breaks)
    breaks.group_by(&:first).transform_values { |rows| rows.map(&:second).sort }
  end

  def separated_by_handoff?(track, candidate)
    earlier, later = [track, candidate].sort_by(&:start_at)

    Tracks::HandoffSplitter.handoff_between?(user, track.tracker_id, earlier.end_at, later.start_at)
  end

  # Check if two tracks are spatially connected (endpoints are close)
  def tracks_spatially_connected?(track1, track2)
    return false unless track1.points.exists? && track2.points.exists?

    same_tracker = track1.tracker_id.present? && track1.tracker_id == track2.tracker_id
    connection_threshold = same_tracker ? SAME_TRACKER_MAX_GAP_METERS : distance_threshold_meters

    track1_start = track1.points.order(:timestamp).first
    track1_end = track1.points.order(:timestamp).last
    track2_start = track2.points.order(:timestamp).first
    track2_end = track2.points.order(:timestamp).last

    # Track1 end connects to Track2 start
    return true if points_are_close?(track1_end, track2_start, connection_threshold)

    # Track2 end connects to Track1 start
    return true if points_are_close?(track2_end, track1_start, connection_threshold)

    # Tracks overlap or are very close
    return true if points_are_close?(track1_start, track2_start, connection_threshold) ||
                   points_are_close?(track1_end, track2_end, connection_threshold)

    false
  end

  # Check if two points are within the specified distance
  def points_are_close?(point1, point2, threshold_meters)
    return false unless point1 && point2

    distance_meters = point1.distance_to_geocoder(point2, :m)
    distance_meters <= threshold_meters
  end

  # Validate that a group of tracks represents a legitimate boundary case
  def valid_boundary_group?(group)
    return false if group.size < 2

    sorted_tracks = group.sort_by(&:start_at)
    max_gap = 1.hour.to_i
    latest_end = sorted_tracks.first.end_at.to_i

    sorted_tracks.drop(1).each do |track|
      return false if track.start_at.to_i - latest_end > max_gap

      latest_end = [latest_end, track.end_at.to_i].max
    end

    true
  end

  def merge_boundary_tracks(track_group)
    return false if track_group.size < 2

    # Links can move to a new owner. Manual segments belong to their original track.
    corrected = TrackSegment.manually_corrected.where(track_id: track_group.map(&:id)).distinct.pluck(:track_id)
    return false if corrected.size > 1

    if @recheck_range && track_group.none? { |track| track.created_at > created_since }
      return false if corrected.any? || track_group.any? { |track| track.import_id || track.shared_links.exists? }
      return false if user.points.where(track_id: track_group.map(&:id))
                          .where('import_id IS NOT NULL OR external_track_id IS NOT NULL').exists?

      keeper = track_group.min_by(&:start_at)
      return extend_kept_track(keeper, track_group - [keeper])
    end

    keeper = track_group.find { |track| track.id == corrected.first } || track_to_keep(track_group)
    return extend_kept_track(keeper, track_group - [keeper]) if keeper

    sorted_tracks = track_group.sort_by(&:start_at)
    boundary_ids = sorted_tracks.map(&:id)

    all_points = sorted_tracks.flat_map { |track| track.points.order(:timestamp).to_a }
    unique_points = all_points.uniq(&:id).sort_by(&:timestamp)
    return false if unique_points.size < 2

    merged_distance = Point.calculate_distance_for_array_geocoder(unique_points, :m)

    success = false
    ActiveRecord::Base.transaction do
      merged_track = create_track_from_points(unique_points, merged_distance)

      unless merged_track
        Rails.logger.warn(
          "Boundary merge skipped for tracks #{boundary_ids.join(',')}: " \
          'no merged track produced'
        )
        raise ActiveRecord::Rollback
      end

      # If the merged span collided with the unique index and reuse_existing_track
      # returned a pre-existing track (not the freshly inserted one), absorbing
      # older+newer into it would corrupt that track's metadata — its path,
      # distance, segments were computed from a different point set. Bail and
      # preserve the boundary tracks for the next pass.
      unless merged_track.previously_new_record? || boundary_ids.include?(merged_track.id)
        Rails.logger.warn(
          'event=tracks.boundary_merge_skipped reason=third_party_collision ' \
          "user_id=#{user.id} boundary_ids=#{boundary_ids.join(',')} " \
          "existing_track_id=#{merged_track.id}"
        )
        raise ActiveRecord::Rollback
      end

      merged_away = sorted_tracks.reject { |t| t.id == merged_track.id }
      Point.where(track_id: merged_away.map(&:id)).update_all(track_id: merged_track.id)
      merged_away.each(&:destroy)
      merged_track.recalculate_path_and_distance! unless merged_track.previously_new_record?
      success = true
    end

    success
  rescue ActiveRecord::RecordNotUnique
    Rails.logger.warn(
      'event=tracks.boundary_merge_failed reason=race_winner_not_visible ' \
      "user_id=#{user.id} boundary_ids=#{sorted_tracks.map(&:id).join(',')}"
    )
    false
  end

  def includes_private_history?(keeper, others, points)
    shared_ids = user.shared_links.active.track.where(resource_id: [keeper, *others].map(&:id)).pluck(:resource_id).uniq
    return false if shared_ids.empty?
    return true if shared_ids.size > 1

    shared_id = shared_ids.first
    return true if points.any? { |point| point.track_id != shared_id && !incoming_ids.include?(point.id) }

    keeper.id != shared_id && keeper.points.where.not(id: incoming_ids.to_a).exists?
  end

  def track_to_keep(track_group)
    track_group.select { |track| track.shared_links.exists? }
               .max_by { |track| track.end_at - track.start_at }
  end

  # Destroying the others nullifies their points, which bumps point revisions.
  # Touching every track first bumps the track revisions of all their months
  # before that, in the order chunks building a new track take them, so
  # concurrent chunks of one user cannot deadlock. The ranges stay as they
  # are, so the keeper cannot collide with an other's range on the unique index.
  # update_all bumps lock_version, so the keeper is locked and reloaded after.
  def extend_kept_track(keeper, others)
    merged = keeper.transaction(requires_new: true) do
      Track.where(id: [keeper, *others].map(&:id)).update_all(updated_at: Time.current)
      keeper.lock!
      raise ActiveRecord::Rollback if TrackSegment.where(track_id: others.map(&:id)).lock_and_check_corrections

      points = Point.where(track_id: others.map(&:id)).order(:id).lock.to_a
      raise ActiveRecord::Rollback if includes_private_history?(keeper, others, points)

      SharedLink.where(resource_type: SharedLink.resource_types[:track], resource_id: others.map(&:id))
                .update_all(resource_id: keeper.id)
      others.each { |track| track.reload.destroy }
      Tracks::TrackExtender.new(user, keeper).extend_with(points)
      true
    end
    !!merged
  rescue ActiveRecord::LockWaitTimeout
    false
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid, ActiveRecord::StaleObjectError,
         ActiveRecord::RecordNotFound => e
    Rails.logger.warn(
      'event=tracks.boundary_merge_failed reason=keep_track ' \
      "user_id=#{user.id} track_id=#{keeper.id} error=#{e.class}"
    )
    false
  rescue StandardError => e
    ExceptionReporter.call(e, "Failed to extend track #{keeper.id} for user #{user.id}")
    false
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
