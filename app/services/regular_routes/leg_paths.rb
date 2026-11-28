# frozen_string_literal: true

module RegularRoutes
  # Builds the path of each leg from the points recorded between its two stays
  # and measures, in PostGIS, how much of each path runs along the other paths
  # of the same place pair.
  #
  # Overlap of two paths is the smaller of "share of A within the corridor
  # around B" and the reverse, so a short path inside a long one does not count
  # as the same route. The corridor is OVERLAP_CORRIDOR_METERS wide on each side.
  class LegPaths
    MIN_DISTANCE_METERS = 500
    OVERLAP_CORRIDOR_METERS = 150
    SIMPLIFY_METERS = 20

    Result = Data.define(:distances, :paths, :overlaps)

    # legs: objects with integer #id, #pair (array of two place ids), #departed_at, #arrived_at
    def initialize(points, legs)
      @points = points
      @legs = legs
    end

    def call
      return Result.new(distances: {}, paths: {}, overlaps: {}) if legs.empty?

      distances = {}
      paths = {}
      overlaps = {}
      ActiveRecord::Base.connection.select_rows(sql).each do |kind, id, other_id, value, path|
        if kind == 'leg'
          distances[id] = value.to_f
          paths[id] = path
        else
          overlaps[[id, other_id]] = value.to_f
        end
      end
      Result.new(distances:, paths:, overlaps:)
    end

    private

    attr_reader :points, :legs

    def sql
      <<~SQL.squish
        WITH legs(id, origin, destination, departed, arrived) AS (VALUES #{leg_rows}),
        pts AS (#{points.select(:timestamp, :lonlat).to_sql}),
        paths AS (
          SELECT legs.id, legs.origin, legs.destination,
                 ST_MakeLine(pts.lonlat::geometry ORDER BY pts.timestamp) AS path
          FROM legs JOIN pts ON pts.timestamp BETWEEN legs.departed AND legs.arrived
          GROUP BY legs.id, legs.origin, legs.destination
          HAVING count(*) >= 2
        ),
        kept AS (
          SELECT id, origin, destination, path, ST_Length(path::geography) AS distance,
                 ST_Simplify(ST_Transform(path, 3857), #{SIMPLIFY_METERS}) AS planar,
                 1 / cos(radians(ST_Y(ST_Centroid(path)))) AS scale
          FROM paths
          WHERE ST_Length(path::geography) >= #{MIN_DISTANCE_METERS}
        )
        SELECT 'leg', id, NULL::bigint, distance, ST_AsGeoJSON(ST_Simplify(path, 0.00005), 5) FROM kept
        UNION ALL
        SELECT 'overlap', a.id, b.id,
               LEAST(#{covered('a', 'b')}, #{covered('b', 'a')}), NULL
        FROM kept a
        JOIN kept b ON a.origin = b.origin AND a.destination = b.destination AND a.id < b.id
      SQL
    end

    # Share of path `inner` that lies within the corridor around path `outer`.
    # Web Mercator stretches distances by 1 / cos(latitude), so the corridor is
    # widened by the same factor to stay OVERLAP_CORRIDOR_METERS on the ground.
    def covered(inner, outer)
      "ST_Length(ST_Intersection(#{inner}.planar, " \
        "ST_Buffer(#{outer}.planar, #{OVERLAP_CORRIDOR_METERS} * #{outer}.scale))) " \
        "/ NULLIF(ST_Length(#{inner}.planar), 0)"
    end

    def leg_rows
      legs.map do |leg|
        values = [leg.id, *leg.pair, leg.departed_at.to_i, leg.arrived_at.to_i].map { Integer(it) }
        "(#{values.join(', ')})"
      end.join(', ')
    end
  end
end
