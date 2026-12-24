# frozen_string_literal: true

class Tracks::PolarTileQuery < Tracks::VectorTileQuery
  MERCATOR_LATITUDE = 85.0511287798066
  WORLD_HALF = WEB_MERCATOR_WORLD / 2
  NORTH_LIMIT = WORLD_HALF + (2 * WEB_MERCATOR_WORLD)
  SOUTH_LIMIT = -WORLD_HALF - (WEB_MERCATOR_WORLD * (EXTENT - 1) / EXTENT)

  private

  def validate_tile_coordinates!
    super
    raise TileCoordinates::InvalidTileCoordinatesError unless z.zero?
  end

  def tile_intersects(path)
    <<~SQL.squish
      (#{path} && ST_MakeEnvelope(-180, #{MERCATOR_LATITUDE}, 180, 90, 4326)
        OR #{path} && ST_MakeEnvelope(-180, -90, 180, -#{MERCATOR_LATITUDE}, 4326)
        OR (ST_XMax(#{path}) - ST_XMin(#{path}) > #{GreatCircleSql::MIN_GAP_DEGREES}
          AND ST_Intersects(#{GreatCircleSql.densified(path)}, #{polar_caps})))
    SQL
  end

  def polar_caps
    "ST_Collect(ST_MakeEnvelope(-180, #{MERCATOR_LATITUDE}, 180, 90, 4326), " \
      "ST_MakeEnvelope(-180, -90, 180, -#{MERCATOR_LATITUDE}, 4326))"
  end

  def visible_segments(path)
    return path unless @privacy_zone_masker.any?

    <<~SQL.squish
      (SELECT ST_LineMerge(ST_Collect(segment.geom))
       FROM ST_DumpSegments(#{path}) AS segment
       WHERE NOT #{@privacy_zone_masker.within_sql('segment.geom::geography')})
    SQL
  end

  def mvt_geom_expression(geometry = 'tracks.original_path')
    path = GreatCircleSql.split_antimeridian(GreatCircleSql.densified(geometry))
    caps = "ST_Intersection(#{path}, #{polar_caps})"
    <<~SQL.squish
      ST_AsMVTGeom(
        ST_ClipByBox2D(
          ST_Transform(#{visible_segments(caps)}, 3857),
          ST_MakeEnvelope(-#{WORLD_HALF}, #{SOUTH_LIMIT}, #{WORLD_HALF}, #{NORTH_LIMIT}, 3857)
        ), ST_TileEnvelope(0, 0, 0), #{EXTENT}, 0, false
      )
    SQL
  end
end
