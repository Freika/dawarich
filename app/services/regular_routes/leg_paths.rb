# frozen_string_literal: true

module RegularRoutes
  # Builds the path of each leg from the points recorded between its two stays
  # and measures, in PostGIS, how much of each path runs along the other paths
  # of the same place pair.
  #
  # Overlap of two paths is the smaller of "share of A within the corridor
  # around B" and the reverse, so a short path inside a long one does not count
  # as the same route. The corridor is OVERLAP_CORRIDOR_METERS wide on each side.
  #
  # Comparing every pair of a busy route is quadratic (a daily commute makes
  # hundreds of trips a year), so each leg is compared only with at most
  # `reference_limit` legs of its place pair: the references, spread evenly
  # over the window so a way the user stopped taking still gets one.
  class LegPaths
    MIN_DISTANCE_METERS = 500
    OVERLAP_CORRIDOR_METERS = 150
    SIMPLIFY_METERS = 20
    REFERENCE_LIMIT = 40

    Result = Data.define(:distances, :paths, :overlaps, :references)

    # legs: objects with integer #id, #pair (array of two place ids), #departed_at, #arrived_at
    def initialize(points, legs, reference_limit: REFERENCE_LIMIT)
      @points = points
      @legs = legs
      @reference_limit = Integer(reference_limit)
    end

    def call
      empty = Result.new(distances: {}, paths: {}, overlaps: {}, references: Set.new)
      return empty if legs.empty?

      rows = ActiveRecord::Base.connection.select_rows(sql)
      rows.each_with_object(empty) do |(kind, id, other_id, value, path), result|
        if kind == 'leg'
          result.distances[id] = value.to_f
          result.paths[id] = path
          result.references << id if other_id
        else
          result.overlaps[[id, other_id]] = value.to_f
        end
      end
    end

    private

    attr_reader :points, :legs, :reference_limit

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
        measured AS (
          SELECT paths.id, paths.origin, paths.destination, paths.path,
                 ST_Length(paths.path::geography) AS distance,
                 ST_Simplify(ST_Transform(paths.path, 3857), #{SIMPLIFY_METERS}) AS planar,
                 1 / cos(radians(ST_Y(ST_Centroid(paths.path)))) AS scale,
                 legs.departed
          FROM paths JOIN legs ON legs.id = paths.id
          WHERE ST_Length(paths.path::geography) >= #{MIN_DISTANCE_METERS}
        ),
        kept AS (
          SELECT *, ST_Buffer(planar, #{OVERLAP_CORRIDOR_METERS} * scale) AS corridor,
                 (row_number() OVER pair_in_time - 1)
                   % CEIL(count(*) OVER pair / #{reference_limit}.0)::int = 0 AS reference
          FROM measured
          WINDOW pair AS (PARTITION BY origin, destination),
                 pair_in_time AS (PARTITION BY origin, destination ORDER BY departed)
        )
        SELECT 'leg', id, CASE WHEN reference THEN 1 END, distance, ST_AsGeoJSON(ST_Simplify(path, 0.00005), 5)
        FROM kept
        UNION ALL
        SELECT 'overlap', a.id, b.id,
               LEAST(#{covered('a', 'b')}, #{covered('b', 'a')}), NULL
        FROM kept a
        JOIN kept b ON a.origin = b.origin AND a.destination = b.destination AND a.id <> b.id
                   AND b.reference AND (NOT a.reference OR a.id < b.id)
      SQL
    end

    # Share of path `inner` that lies within the corridor around path `outer`.
    # Web Mercator stretches distances by 1 / cos(latitude), so the corridor is
    # widened by the same factor to stay OVERLAP_CORRIDOR_METERS on the ground.
    def covered(inner, outer)
      "ST_Length(ST_Intersection(#{inner}.planar, #{outer}.corridor)) / NULLIF(ST_Length(#{inner}.planar), 0)"
    end

    def leg_rows
      legs.map do |leg|
        values = [leg.id, *leg.pair, leg.departed_at.to_i, leg.arrived_at.to_i].map { Integer(it) }
        "(#{values.join(', ')})"
      end.join(', ')
    end
  end
end
