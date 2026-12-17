# frozen_string_literal: true

class Points::HexagonTileQuery
  include TileCoordinates

  Result = Data.define(:tile) do
    def truncated? = false
  end

  WORLD_METERS = 40_075_016.69
  FETCH_SIZE = 10_000
  EXTENT = 8192
  BUFFER = 128

  def initialize(scope:, z:, x:, y:) # rubocop:disable Naming/MethodParameterName
    @scope = scope
    @z = parse_integer(z)
    @x = parse_integer(x)
    @y = parse_integer(y)
    validate_tile_coordinates!
    @resolution = ((@z / 2) + 2).clamp(3, 9)
  end

  def call
    @deadline = monotonic_ms + VectorTileTimeout.query_timeout_ms
    VectorTileTimeout.within(Point.connection, 'HexagonTile') do |connection|
      cells = cell_counts(connection)
      remaining_ms
      next Result.new('') if cells.empty?

      sql = tile_sql(connection, cells)
      connection.execute("SET LOCAL statement_timeout = #{remaining_ms}")
      Result.new(connection.select_value(sql))
    end
  end

  private

  attr_reader :scope, :z, :x, :y, :resolution

  def monotonic_ms
    Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)
  end

  def remaining_ms
    remaining = @deadline - monotonic_ms
    raise ActiveRecord::QueryCanceled, 'Hexagon tile deadline exceeded' unless remaining.positive?

    remaining
  end

  def candidates
    return scope if z.zero?

    width = WORLD_METERS / (1 << z)
    radius = width * 0.75 + (4 * H3.edge_length_m(resolution))
    scope.where(<<~SQL.squish, z, x, y, radius)
      ST_DWithin(points.lonlat, ST_Transform(ST_Centroid(ST_TileEnvelope(?, ?, ?)), 4326)::geography, ?, false)
    SQL
  end

  def cell_counts(connection)
    counts = Hash.new(0)
    coordinates = candidates.unscope(:select, :order).select(
      'ST_Y(points.lonlat::geometry), ST_X(points.lonlat::geometry), COUNT(*)'
    ).group('1, 2')
    connection.execute("DECLARE hexagon_points NO SCROLL CURSOR FOR #{coordinates.to_sql}")
    loop do
      connection.execute("SET LOCAL statement_timeout = #{remaining_ms}")
      rows = connection.exec_query("FETCH FORWARD #{FETCH_SIZE} FROM hexagon_points").rows
      rows.each do |lat, lon, count|
        counts[H3.from_geo_coordinates([lat, lon], resolution)] += count
      end
      break if rows.size < FETCH_SIZE
    end
    connection.execute('CLOSE hexagon_points')
    counts
  end

  def tile_sql(connection, cells)
    payload = cells.each_with_index.flat_map do |(cell, count), index|
      remaining_ms if (index % 512).zero?
      polygons(cell).map { |ring| [cell.to_s(16), count, ring] }
    end
    <<~SQL.squish
      WITH features AS (
        SELECT item->>0 AS h3_index, (item->>1)::bigint AS count,
               log((item->>1)::float8) AS log_count,
               ST_AsMVTGeom(ST_GeomFromText(item->>2, 3857),
                            ST_TileEnvelope(#{z}, #{x}, #{y}), #{EXTENT}, #{BUFFER}, true) AS geom
        FROM jsonb_array_elements(#{connection.quote(payload.to_json)}::jsonb) AS item
      )
      SELECT ST_AsMVT(features, 'hexagons', #{EXTENT}, 'geom')
      FROM features WHERE geom IS NOT NULL AND ST_Dimension(geom) = 2
    SQL
  end

  def polygons(cell)
    boundary = H3.to_boundary(cell)
    lngs = boundary.map(&:last)
    wraps = lngs.max - lngs.min > 180
    offsets = wraps ? [-360, 0] : [0]
    offsets.map do |offset|
      ring = boundary.map do |lat, lon|
        lon += 360 if wraps && lon.negative?
        northing = Math.asinh(Math.tan(lat.clamp(-89.99, 89.99) * Math::PI / 180))
        "#{(lon + offset) * WORLD_METERS / 360} #{northing * WORLD_METERS / (2 * Math::PI)}"
      end
      "POLYGON((#{(ring + [ring.first]).join(',')}))"
    end
  end
end
