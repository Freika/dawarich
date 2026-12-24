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

  def mvt_geom_expression(geometry = 'tracks.original_path')
    path = GreatCircleSql.split_antimeridian(GreatCircleSql.densified(geometry))
    <<~SQL.squish
      ST_AsMVTGeom(
        ST_ClipByBox2D(
          ST_Transform(ST_Intersection(#{privacy_clip(path)}, #{polar_caps}), 3857),
          ST_MakeEnvelope(-#{WORLD_HALF}, #{SOUTH_LIMIT}, #{WORLD_HALF}, #{NORTH_LIMIT}, 3857)
        ), ST_TileEnvelope(0, 0, 0), #{EXTENT}, 0, false
      )
    SQL
  end
end
