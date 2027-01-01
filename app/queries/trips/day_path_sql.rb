# frozen_string_literal: true

module Trips
  class DayPathSql
    def initialize(points_scope:, timezone:, gap_seconds:, excluded_sql: nil, segment_sql: nil,
                   track_points: nil)
      @points_scope = points_scope
      @track_points = track_points
      @timezone = timezone
      @gap_seconds = gap_seconds.to_i
      @excluded_sql = excluded_sql.presence || 'false'
      @segment_sql = segment_sql.presence || 'true'
    end

    # A track is drawn whole, as the map draws it: a segment across midnight
    # belongs to the day it started and a pause inside the track stays joined.
    # Points without a track are split at midnight and at long gaps.
    def sql(track_id_sql:)
      day_sql = track_id_sql ? 'previous_day' : 'day'

      <<~SQL.squish
        SELECT #{day_sql} AS day,
          ST_LineMerge(ST_Collect(ST_MakeLine(previous_position, position) ORDER BY timestamp)) AS path,
          MIN(previous_timestamp) AS start_timestamp, MAX(timestamp) AS end_timestamp
        FROM (
          SELECT ordered.*,
            LAG(position) OVER kept AS previous_position,
            LAG(timestamp) OVER kept AS previous_timestamp,
            LAG(sequence) OVER kept AS previous_sequence,
            LAG(day) OVER kept AS previous_day
          FROM (
            #{numbered_points_sql(track_id_sql)}
          ) AS ordered
          WHERE NOT ordered.excluded
          WINDOW kept AS (ORDER BY timestamp, id)
        ) AS kept_points
        WHERE #{segment_conditions(tracked: track_id_sql.present?).join(' AND ')}
        GROUP BY #{day_sql}
      SQL
    end

    private

    # Number each candidate's observations before device selection. A gap in
    # those numbers means a point was dropped, even if the pause was short.
    # Only the caller's filtered scope ever supplies coordinates.
    def track_order_join(track_id_sql)
      return unless track_id_sql && @track_points

      observations = @track_points.route_observations.where.not(lonlat: nil).reorder(nil)
      <<~SQL.squish
        JOIN (
          SELECT id, ROW_NUMBER() OVER (ORDER BY timestamp, id) AS sequence
          FROM (#{observations.select(:id, :timestamp, :track_id).to_sql}) AS observations
          WHERE track_id = #{track_id_sql}
        ) AS track_order ON track_order.id = points.id
      SQL
    end

    # Points without a track are numbered among all observations, tracked ones included, before the tracked
    # points are filtered out. Two points without a track that have a track between them then get sequence
    # numbers more than one apart, so they are not joined by a straight line across the track.
    def numbered_points_sql(track_id_sql)
      columns = <<~SQL.squish
        SELECT points.id, points.track_id, points.timestamp, points.lonlat::geometry AS position,
          (to_timestamp(points.timestamp) AT TIME ZONE #{quoted_timezone})::date AS day,
          #{sequence_sql(track_id_sql)} AS sequence,
          (#{@excluded_sql}) AS excluded
        FROM (#{points_sql}) AS points
        #{track_order_join(track_id_sql)}
      SQL
      return "#{columns} WHERE #{track_predicate(track_id_sql)}" if track_id_sql

      <<~SQL.squish
        SELECT * FROM (#{columns}) AS numbered
        WHERE #{track_predicate(track_id_sql).gsub('points.', 'numbered.')}
      SQL
    end

    def sequence_sql(track_id_sql)
      return 'track_order.sequence' if track_id_sql && @track_points

      'ROW_NUMBER() OVER (ORDER BY points.timestamp, points.id)'
    end

    def segment_conditions(tracked:)
      conditions = ['previous_position IS NOT NULL', 'sequence - previous_sequence = 1', @segment_sql]
      conditions << "timestamp - previous_timestamp <= #{@gap_seconds}" unless tracked
      conditions << 'previous_day = day' unless tracked
      conditions
    end

    def points_sql
      @points_scope.route_observations.except(:select, :order, :includes, :preload, :eager_load)
                   .where.not(lonlat: nil)
                   .select('points.id, points.timestamp, points.lonlat, points.track_id')
                   .to_sql
    end

    def track_predicate(track_id_sql)
      track_id_sql ? "points.track_id = #{track_id_sql}" : 'points.track_id IS NULL'
    end

    def quoted_timezone
      ActiveRecord::Base.connection.quote(@timezone)
    end
  end
end
