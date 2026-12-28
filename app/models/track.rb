# frozen_string_literal: true

class Track < ApplicationRecord
  include Calculateable
  include Demoable
  include DistanceConvertible

  TRANSPORTATION_MODES = {
    unknown: 0,
    stationary: 1,
    walking: 2,
    running: 3,
    cycling: 4,
    driving: 5,
    bus: 6,
    train: 7,
    flying: 8,
    boat: 9,
    motorcycle: 10
  }.freeze

  MAP_MATCHING_STATUSES = {
    pending: 0,
    matched: 1,
    partial: 2,
    rejected: 3,
    skipped: 4,
    failed: 5
  }.freeze

  belongs_to :user
  has_many :points, dependent: :nullify
  has_many :track_segments, dependent: :destroy
  has_many :shared_links, -> { where(resource_type: SharedLink.resource_types[:track]) },
           foreign_key: :resource_id, inverse_of: false, dependent: :destroy

  enum :dominant_mode, TRANSPORTATION_MODES, prefix: true
  enum :map_matching_status, MAP_MATCHING_STATUSES, prefix: true

  validates :start_at, :end_at, :original_path, presence: true
  validates :distance, :avg_speed, :duration, numericality: { greater_than_or_equal_to: 0 }

  after_update :recalculate_path_and_distance!, if: lambda {
    !@saving_snapshot && (saved_change_to_start_at? || saved_change_to_end_at?) && points.exists?
  }
  after_create_commit :broadcast_track_created
  after_update_commit :broadcast_track_updated
  after_destroy_commit :broadcast_track_destroyed

  # Track tiles carry this row's geometry and properties, so any write must
  # invalidate the tile epoch. Previous start/end years are collected in
  # before_update (not read from saved_changes at commit time) because the
  # recalculate_path_and_distance! callback performs a nested save that
  # overwrites saved_changes before after_commit fires.
  before_update :clear_obsolete_match, if: :will_save_change_to_original_path?
  before_update :collect_tile_epoch_stamps
  after_commit :bump_tile_epoch, on: %i[create destroy]
  after_commit :flush_tile_epoch_stamps, on: :update

  scope :by_mode, ->(mode) { where(dominant_mode: mode) }
  scope :with_unknown_mode, -> { where(dominant_mode: :unknown) }
  scope :with_detected_mode, -> { where.not(dominant_mode: :unknown) }
  scope :without_phantom_stationary, lambda { |distance_threshold_m|
    where('NOT (dominant_mode = ? AND distance < ?)',
          dominant_modes[:stationary], distance_threshold_m)
  }

  def map_matching_result?
    matched_path.present? && (map_matching_status_matched? || map_matching_status_partial?)
  end

  def self.empty_map_matching
    { matched_path: nil, map_matching_input_digest: nil, map_matching_data: {},
      map_matching_status: nil, map_matched_at: nil }
  end

  def write_map_matching!(attributes, broadcast: false)
    update_columns(attributes)
    ActiveRecord.after_all_transactions_commit do
      bump_tile_epoch
      broadcast_track_update('updated') if broadcast
    end
  end

  # The snapshot already contains the new path and metrics for these bounds.
  def save_recalculated_snapshot!
    @saving_snapshot = true
    save!
  ensure
    @saving_snapshot = false
  end

  # Convert raw distance + duration into a stored avg_speed (km/h),
  # capped to the column's precision limit.
  def self.avg_speed_kmh(distance_meters, duration_seconds)
    return 0.0 if duration_seconds.to_i <= 0 || distance_meters.to_i <= 0

    speed_mps = distance_meters.to_f / duration_seconds
    speed_kmh = (speed_mps * 3.6).round(2)
    [speed_kmh, 999_999.99].min
  end

  # Bulk-delete tracks (and their segments) by id. delete_all skips the
  # after_destroy callback, so the destroyed broadcast is replayed explicitly
  # to keep live maps from showing the removed route until reload.
  def self.delete_orphaned(ids)
    ids = Array(ids).uniq
    return 0 if ids.empty?

    rows = []
    transaction do
      rows = where(id: ids).where.missing(:points)
                           .lock('FOR UPDATE OF tracks')
                           .pluck(:id, :user_id, :start_at, :end_at)
      next if rows.empty?

      orphan_ids = rows.map(&:first)
      TrackSegment.where(track_id: orphan_ids).delete_all
      where(id: orphan_ids).delete_all
    end
    return 0 if rows.empty?

    owners = rows.map { |id, user_id, _, _| [id, user_id] }
    deleted = rows.size
    # delete_all skips after_commit, so the epoch bump (like the broadcast
    # below) must be replayed explicitly or deleted tracks 304 forever.
    rows.group_by { |_, user_id, _, _| user_id }.each do |user_id, user_rows|
      stamps = user_rows.flat_map { |_, _, start_at, end_at| [start_at.to_i, end_at.to_i] }
      # Range covers multi-year interiors; still one bump call per user.
      Tracks::TileEpoch.bump_range(user_id, stamps.min, stamps.max)
    end
    broadcast_destroyed(owners)
    deleted
  rescue ActiveRecord::InvalidForeignKey
    Rails.logger.info("event=tracks.orphan_delete_aborted count=#{ids.size}")
    0
  end

  def self.broadcast_destroyed(track_owner_pairs)
    users = User.where(id: track_owner_pairs.map(&:last).uniq).index_by(&:id)

    track_owner_pairs.each do |track_id, user_id|
      user = users[user_id]
      next unless user

      TracksChannel.broadcast_to(user, { action: 'destroyed', track_id: track_id })
    end
  end
  private_class_method :broadcast_destroyed

  def recalculate_extra_metrics
    bounds = points.pick(Arel.sql('MIN(timestamp), MAX(timestamp)'))
    return if bounds.nil? || bounds.compact.size < 2

    self.duration = bounds[1] - bounds[0]
    self.avg_speed = self.class.avg_speed_kmh(distance, duration)
  end

  def self.last_for_day(user, day)
    day_start = day.beginning_of_day
    day_end = day.end_of_day

    where(user: user)
      .where(end_at: day_start..day_end)
      .order(end_at: :desc)
      .first
  end

  # Splits on time gaps only, ignoring distance for map parity, as in Tracks::Segmentation.
  def self.segment_points_in_sql(user_id, start_timestamp, end_timestamp, time_threshold_minutes,
                                 untracked_only: false, stop_radius_meters: nil, stop_break_ids: nil)
    time_threshold_seconds = time_threshold_minutes * 60
    user = User.find(user_id)
    stop_thresholds = Tracks::StationaryStops.thresholds_for(user, time_threshold_seconds)
    day_boundary_timezone = Tracks::DayBoundary.new(user).timezone

    stop_break_ids ||= stationary_break_point_ids(user_id, start_timestamp, end_timestamp, stop_thresholds,
                                                  stop_radius_meters)

    # Compute route breaks before filtering out owned points. Realtime
    # also splits on changes of ownership. A lone fix on either side of
    # a real boundary can still extend its neighbour on the journey side.
    realtime = untracked_only && block_given?
    segment_break = if untracked_only
                      'CASE WHEN track_id IS DISTINCT FROM prev_track_id THEN 1 ELSE is_break END'
                    else
                      'is_break'
                    end
    sql = <<~SQL
      WITH points_with_gaps AS (
        SELECT
          id,
          timestamp,
          lonlat,
          tracker_id,
          track_id,
          LAG(id) OVER tracker AS prev_id,
          LAG(track_id) OVER tracker as prev_track_id,
          LAG(lonlat) OVER tracker as prev_lonlat,
          LAG(timestamp) OVER tracker as prev_timestamp,
          ST_Distance(
            lonlat::geography,
            LAG(lonlat) OVER tracker::geography
          ) as distance_meters,
          (timestamp - LAG(timestamp) OVER tracker) as time_diff_seconds
        FROM points
        WHERE user_id = $1 AND timestamp BETWEEN $2 AND $3 AND (anomaly IS NOT TRUE)
          AND #{Point::ROUTE_OBSERVATION_SQL}
        WINDOW tracker AS (PARTITION BY tracker_id ORDER BY timestamp, id)
      ),
      segment_breaks AS (
        SELECT points_with_gaps.*,
          CASE
            WHEN prev_lonlat IS NULL THEN 1
            WHEN time_diff_seconds > $4 THEN 1
            WHEN stop_breaks.id IS NOT NULL THEN 1
            WHEN (to_timestamp(timestamp) AT TIME ZONE $6::text)::date
              <> (to_timestamp(prev_timestamp) AT TIME ZONE $6::text)::date THEN 1
            ELSE 0
          END as is_break
        FROM points_with_gaps
        LEFT JOIN unnest($5::bigint[]) AS stop_breaks(id) ON stop_breaks.id = points_with_gaps.id
      ),
      segments AS (
        SELECT *,
          LEAD(is_break) OVER tracker AS next_break,
          LEAD(id) OVER tracker AS next_id,
          LEAD(track_id) OVER tracker AS next_track_id,
          SUM(#{segment_break}) OVER tracker AS segment_id
        FROM segment_breaks
        WINDOW tracker AS (PARTITION BY tracker_id ORDER BY timestamp, id ROWS UNBOUNDED PRECEDING)
      )
      SELECT
        tracker_id,
        segment_id,
        MAX(prev_id) FILTER (WHERE prev_track_id IS NOT NULL AND is_break = 0) AS previous_anchor,
        MAX(next_id) FILTER (WHERE next_track_id IS NOT NULL AND next_break = 0) AS following_anchor,
        bool_and(next_break IS NULL) AS open_end,
        array_agg(id ORDER BY timestamp, id) as point_ids,
        count(*) as point_count,
        min(timestamp) as start_timestamp,
        max(timestamp) as end_timestamp,
        sum(COALESCE(distance_meters, 0)) as total_distance_meters
      FROM segments
      #{'WHERE track_id IS NULL' if untracked_only}
      GROUP BY tracker_id, segment_id
      HAVING count(*) >= 2
        #{'OR bool_or(prev_track_id IS NOT NULL AND is_break = 0 AND next_break IS DISTINCT FROM 0)' if realtime}
        #{'OR bool_or(next_track_id IS NOT NULL AND next_break = 0 AND is_break = 1)' if realtime}
      ORDER BY tracker_id NULLS FIRST, segment_id
    SQL

    results = Point.connection.exec_query(
      sql,
      'segment_points_in_sql',
      [user_id, start_timestamp, end_timestamp, time_threshold_seconds, "{#{stop_break_ids.join(',')}}",
       day_boundary_timezone]
    )

    # Convert results to segment data
    singletons = []
    segments_data = []
    results.each do |row|
      point_ids = parse_postgres_array(row['point_ids'])
      if realtime && point_ids.one?
        anchor_id = row['previous_anchor'] || row['following_anchor']
        singletons << [anchor_id.to_i, point_ids.first, row['open_end']]
        next
      end

      segments_data << {
        segment_id: row['segment_id'].to_i,
        tracker_id: row['tracker_id'],
        point_ids: point_ids,
        point_count: row['point_count'].to_i,
        start_timestamp: row['start_timestamp'].to_i,
        end_timestamp: row['end_timestamp'].to_i,
        total_distance_meters: row['total_distance_meters'].to_f
      }
    end

    yield singletons if realtime
    segments_data
  end

  # Segments leave stationary presence out, so a break on such a point moves to the next
  # route point.
  def self.stationary_break_point_ids(...)
    stationary_breaks(...).filter_map(&:last).uniq
  end

  # [tracker_id, timestamp, id of the first route point from the break on] of every break.
  # Stop detection reads tracked points and the history before the window too, so a
  # stop is recognized however the realtime lookback window cuts it.
  def self.stationary_breaks(user_id, start_timestamp, end_timestamp, threshold_seconds, radius_meters = nil)
    history_start = start_timestamp - Tracks::StationaryStops.context_seconds(threshold_seconds)
    radius_meters ||= Tracks::StationaryStops.radius_for(User.find(user_id))

    Point.not_anomaly
         .where(user_id: user_id, timestamp: history_start..end_timestamp)
         .order(:tracker_id, :timestamp, :id)
         .pluck(:tracker_id, :id, :timestamp, Arel.sql('ST_X(lonlat::geometry)'), Arel.sql('ST_Y(lonlat::geometry)'),
                :velocity, :accuracy, :course, :course_accuracy, Arel.sql("motion_data->'motion'"),
                Arel.sql("(#{Point::ROUTE_OBSERVATION_SQL})"))
         .chunk_while { |previous, row| previous[0] == row[0] }
         .flat_map do |rows|
           route_ids = rows.reverse.each_with_object([]) { |row, ids| ids << (row.last ? row[1] : ids.last) }.reverse

           Tracks::StationaryStops.break_indexes(rows.map { |row| row[2...-1] }, threshold_seconds, radius_meters)
                                  .map { |index| [rows[index][0], rows[index][2], route_ids[index]] }
         end
  end

  # Get actual Point objects for each segment with pre-calculated distances
  def self.get_segments_with_points(user_id, start_timestamp, end_timestamp, time_threshold_minutes,
                                    **options, &on_boundaries)
    segments_data = segment_points_in_sql(
      user_id,
      start_timestamp,
      end_timestamp,
      time_threshold_minutes,
      **options,
      &on_boundaries
    )

    point_ids = segments_data.flat_map { |seg| seg[:point_ids] }
    points_by_id = Point.where(id: point_ids).index_by(&:id)

    segments_data.map do |seg_data|
      {
        points: seg_data[:point_ids].map { |id| points_by_id[id] }.compact,
        pre_calculated_distance: seg_data[:total_distance_meters],
        start_timestamp: seg_data[:start_timestamp],
        end_timestamp: seg_data[:end_timestamp],
        tracker_id: seg_data[:tracker_id]
      }
    end
  end

  # Parse PostgreSQL array format like "{1,2,3}" into Ruby array
  def self.parse_postgres_array(pg_array_string)
    return [] if pg_array_string.blank?

    # Remove curly braces and split by comma
    pg_array_string.gsub(/[{}]/, '').split(',').map(&:to_i)
  end

  def activity_breakdown
    track_segments.group(:transportation_mode).sum(:duration)
  end

  MOVING_DISTANCE_THRESHOLD_M = 50

  # update_column skips after_commit, and dominant_mode is a tile property —
  # bump the epoch explicitly or annotated tracks 304 with the old mode.
  def update_dominant_mode!
    segments = track_segments.reload
    mode = segments.empty? ? :unknown : (self.class.pick_dominant_mode(segments) || :unknown)
    update_column(:dominant_mode, mode)
    Tracks::TileEpoch.bump_range(user_id, start_at.to_i, end_at.to_i)
  end

  def self.pick_dominant_mode(segments)
    distance_by_mode = Hash.new(0)
    duration_by_mode = Hash.new(0)
    segments.sort_by { |segment| segment.id || Float::INFINITY }.each do |s|
      distance_by_mode[s.transportation_mode] += s.distance.to_i
      duration_by_mode[s.transportation_mode] += s.duration.to_i
    end

    moving = distance_by_mode.reject do |mode, dist|
      %w[stationary unknown].include?(mode.to_s) || dist < MOVING_DISTANCE_THRESHOLD_M
    end

    if moving.any?
      moving.max_by { |mode, dist| [dist, duration_by_mode[mode]] }&.first
    else
      duration_by_mode.max_by { |_, dur| dur }&.first
    end
  end

  def broadcast_geojson_updated
    Rails.logger.info "[Track#broadcast_geojson_updated] Broadcasting track #{id} to user #{user_id}"
    geojson = Tracks::GeojsonSerializer.new(self).call
    geojson_feature = Maps::PrivacyZoneMasker.new(user).mask_track_features(geojson)[:features].first
    return if geojson_feature.nil?

    Rails.logger.info "[Track#broadcast_geojson_updated] GeoJSON feature id: #{geojson_feature[:properties][:id]}"

    TracksChannel.broadcast_to(user, { action: 'geojson_updated', track: geojson_feature })

    Rails.logger.info "[Track#broadcast_geojson_updated] Broadcast complete for track #{id}"
  end

  # Used by composite mutations which publish a richer, versioned event after
  # commit. The flag is instance-local and consumed by the next update commit.
  def suppress_next_update_broadcast!
    @suppress_next_update_broadcast = true
  end

  private

  def clear_obsolete_match
    assign_attributes(Track.empty_map_matching)
  end

  def bump_tile_epoch
    Tracks::TileEpoch.bump_range(user_id, start_at.to_i, end_at.to_i)
  rescue StandardError => e
    report_post_commit_failure('tile_epoch', e)
  end

  def collect_tile_epoch_stamps
    stamps = (@tile_epoch_stamps ||= [])
    [start_at_was, end_at_was, start_at, end_at].compact.each { |time| stamps << time.to_i }
  end

  def flush_tile_epoch_stamps
    stamps = @tile_epoch_stamps
    @tile_epoch_stamps = nil
    return bump_tile_epoch if stamps.blank?

    # Range, not per-stamp years: a multi-year track's INTERIOR years must
    # invalidate too, or a moved track 304s inside them.
    Tracks::TileEpoch.bump_range(user_id, stamps.min, stamps.max)
  rescue StandardError => e
    report_post_commit_failure('tile_epoch', e)
  end

  def broadcast_track_created
    broadcast_track_update('created')
  end

  def broadcast_track_updated
    if @suppress_next_update_broadcast
      @suppress_next_update_broadcast = false
      return
    end

    broadcast_track_update('updated')
  end

  def broadcast_track_destroyed
    TracksChannel.broadcast_to(user, { action: 'destroyed', track_id: id })
  rescue StandardError => e
    report_post_commit_failure('broadcast_destroyed', e)
  end

  def broadcast_track_update(action)
    payload = TrackSerializer.new(self).call
    original_path = Maps::PrivacyZoneMasker.new(user).clip_wkt(payload[:original_path])
    return if original_path.nil?

    TracksChannel.broadcast_to(
      user, {
        action: action,
        track: payload.merge(original_path:)
      }
    )
  rescue StandardError => e
    report_post_commit_failure("broadcast_#{action}", e)
  end

  def report_post_commit_failure(event, error)
    Rails.logger.error(
      "event=track.post_commit_failed operation=#{event} error_class=#{error.class} track_id=#{id}"
    )
    ActiveSupport::Notifications.instrument('track.post_commit_failure', operation: event)
    record_post_commit_failure_metric(event)
    ExceptionReporter.call(error, "Failed Track post-commit #{event}")
  rescue StandardError
    nil
  end

  def record_post_commit_failure_metric(event)
    Yabeda.dawarich_map.post_commit_failures_total.increment({ operation: "track_#{event}" })
  rescue StandardError => e
    Rails.logger.warn("event=track.metrics_failed error_class=#{e.class}")
  end
end
