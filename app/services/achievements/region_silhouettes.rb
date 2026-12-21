# frozen_string_literal: true

module Achievements
  # Shared, cached SVG geometry for the whole collection, earned or locked.
  class RegionSilhouettes
    TOLERANCE = 0.02
    # Boundary sources disagree along disputed lines, leaving hairline slivers
    # and stranded fragments; drop small pieces only where they touch the cut.
    DISPUTED_EDGE = 0.002
    FRAGMENT_SHARE = 0.01
    FRAGMENT_REACH = 0.03

    ARTWORK_PATH = 'lib/assets/subdivision_artwork.json.gz'
    CACHE_VERSION = 9
    CACHE_TTL = 1.week

    # Artwork framing only: never change the boundaries used to award visits.
    # Select whole polygons, preserving nearby islands (e.g. Corsica/Balearics).
    # Do not use a generic "largest polygon" rule: it destroys archipelagos.
    # Country and subdivision codes never collide, so both levels share it.
    FRAMES = {
      'GB' => [-9, 49, 2, 61],
      'FR' => [-6, 41, 10, 52],
      'PT' => [-10, 36, -6, 43],
      'NO' => [3, 57, 34, 72],
      'NL' => [3, 50, 8, 54],
      'ES' => [-10, 35, 5, 44.5],
      'CL' => [-76, -56.5, -66, -17],
      'CL-VS' => [-72.5, -34.5, -69.5, -31.5],
      'MX-COL' => [-105, 18, -103, 20]
    }.freeze

    # A continent's membership includes entire countries, but its illustration
    # is a regional atlas window, not every overseas possession of its members.
    COLLECTION_FRAMES = {
      'continent_europe' => [-25, 34, 60, 72],
      'thematic_benelux_v1' => [2, 49, 8, 54],
      'thematic_baltics_v1' => [20, 53, 29, 60],
      'thematic_scandinavia_v1' => [3, 54, 34, 72],
      'thematic_balkans_v1' => [13, 34.5, 30, 47]
    }.freeze

    # Illustrations are optional per code. A changed/custom boundary must
    # never silently acquire the illustration of an older geometry.
    def self.subdivision_artwork
      @subdivision_artwork ||= Zlib::GzipReader.open(Rails.root.join(ARTWORK_PATH)) do |file|
        JSON.parse(file.read, freeze: true)
      end
    end

    def self.collection(codes:, key: nil)
      new(level: :country, codes: codes).collection(key: key)
    end

    def collection(key: nil)
      return nil if @codes.empty?

      digest = Digest::SHA256.hexdigest(@codes.sort.join('/'))
      Rails.cache.fetch("#{cache_key('collection')}/#{key}/#{digest}", expires_in: CACHE_TTL) do
        build_shapes(collection_sql(key)).fetch('collection', false)
      end || nil
    end

    def initialize(level:, codes:)
      @level = level
      @codes = codes
    end

    def call
      return {} if @codes.empty? || !%i[country subdivision].include?(@level)

      cached = Rails.cache.read_multi(*@codes.map { |code| cache_key(code) })
      missing = @codes.reject { |code| cached.key?(cache_key(code)) }
      built = missing.empty? ? {} : build(missing)

      missing.each { |code| Rails.cache.write(cache_key(code), built[code] || false, expires_in: CACHE_TTL) }

      @codes.each_with_object({}) do |code, shapes|
        shape = built[code] || cached[cache_key(code)]
        shapes[code] = shape if shape
      end
    end

    private

    def cache_key(code)
      "achievements/silhouette/v#{CACHE_VERSION}/#{@level}/#{code}"
    end

    def build(codes)
      build_shapes(sql(codes))
    end

    def build_shapes(query)
      ApplicationRecord.connection.select_rows(query).each_with_object({}) do |row, shapes|
        code, path, xmin, ymin, xmax, ymax = row
        width = xmax.to_f - xmin.to_f
        height = ymax.to_f - ymin.to_f
        next if path.blank? || width.zero? || height.zero?

        # ST_AsSVG emits Y negated (SVG's axis points down), so the viewBox
        # starts at -ymax rather than ymin.
        viewbox = [xmin.to_f, -ymax.to_f, width, height].map { |value| value.round(4) }.join(' ')
        shapes[code] = { path: path, viewbox: viewbox }
      end
    end

    # Substitute only matching artwork before the normal dispute mask,
    # framing and longitude handling. The regions table is never modified.
    def boundaries_sql(codes)
      connection = ApplicationRecord.connection
      quoted = codes.map { |code| connection.quote(code) }.join(', ')
      if @level == :country
        return "SELECT iso_a2 AS code, geom::geometry AS g FROM countries WHERE iso_a2 IN (#{quoted})"
      end

      artwork = self.class.subdivision_artwork.slice(*codes)
      <<~SQL.squish
        SELECT r.code, COALESCE(ST_GeomFromText(a.value->>1, 4326), r.geom) AS g
        FROM regions r
        LEFT JOIN jsonb_each(#{connection.quote(artwork.to_json)}::jsonb) a
          ON a.key = r.code AND a.value->>0 = md5(ST_AsBinary(r.geom, 'XDR'))
        WHERE r.code IN (#{quoted})
      SQL
    end

    def source_sql(codes)
      <<~SQL.squish
        SELECT code,
               CASE WHEN mask IS NULL THEN g ELSE (
                 SELECT ST_Collect(part.geom)
                 FROM ST_Dump(ST_CollectionExtract(ST_Difference(ST_MakeValid(g), mask), 3)) AS part
                 WHERE ST_Area(part.geom) >= #{FRAGMENT_SHARE} * ST_Area(g)
                    OR NOT ST_DWithin(part.geom, mask, #{FRAGMENT_REACH})
               ) END AS g0
        FROM (
          SELECT code, g, (
            SELECT ST_Buffer(ST_Union(d.geom), #{DISPUTED_EDGE}) FROM disputed_areas d WHERE ST_Intersects(d.geom, g)
          ) AS mask
          FROM (#{boundaries_sql(codes)}) source
        ) masked
      SQL
    end

    def sql(codes)
      # Older installs can store a territory and its mainland under one ISO code.
      # Frame their combined outline once, before the result is keyed by code.
      source = source_sql(codes)
      if @level == :country
        source = <<~SQL.squish
          SELECT code, ST_CollectionExtract(ST_Collect(g0), 3) AS g0
          FROM (#{source}) boundaries GROUP BY code
        SQL
      end
      shapes_sql(source, "SELECT code, #{framed_geometry_sql} AS g0 FROM src", resolution: 500)
    end

    def collection_sql(key)
      frame = COLLECTION_FRAMES[key]
      geometry = frame ? "ST_CollectionExtract(ST_Intersection(g0, #{envelope_sql(frame)}), 3)" : 'g0'

      # Start from raw boundaries, not independently framed/unwrapped cards:
      # a collection needs one common longitude domain and includes overseas
      # land in world achievements. Pacific collections can unwrap together.
      shapes_sql(source_sql(@codes), <<~SQL.squish)
        SELECT 'collection' AS code, ST_CollectionExtract(ST_Collect(#{geometry}), 3) AS g0 FROM src
      SQL
    end

    def framed_geometry_sql
      cases = FRAMES.map do |code, frame|
        <<~SQL.squish
          WHEN '#{code}' THEN COALESCE(
            (SELECT ST_Collect(part.geom) FROM ST_Dump(g0) AS part
             WHERE ST_Intersects(part.geom, #{envelope_sql(frame)})), g0)
        SQL
      end.join(' ')
      "CASE code #{cases} ELSE g0 END"
    end

    def envelope_sql(frame)
      "ST_MakeEnvelope(#{frame.join(', ')}, 4326)"
    end

    def shapes_sql(source, framed, resolution: 80)
      # Single cards need sub-pixel detail at 300px. Collections use a coarser
      # tolerance to keep continent payloads bounded.
      # Tolerance adapts to the geometry's extent so small countries keep a
      # recognizable outline instead of collapsing into a blob.
      # Materialize expensive stages once; inlining duplicates their subqueries.
      # Only unwrap shapes fitting a hemisphere. A world map must not move its
      # seam to Greenwich just because that saves a few degrees of empty space.
      <<~SQL.squish
        WITH src AS (#{source}),
        framed AS MATERIALIZED (#{framed}),
        shifted AS MATERIALIZED (
          SELECT code, g0, ST_ShiftLongitude(g0) AS shifted FROM framed
        ),
        unwrapped AS MATERIALIZED (
          SELECT code,
                 CASE WHEN ST_XMax(g0) - ST_XMin(g0) > 180
                           AND ST_XMax(shifted) - ST_XMin(shifted) < 180
                      THEN shifted ELSE g0 END AS g0
          FROM shifted
        ),
        shapes AS MATERIALIZED (
          SELECT code,
                 ST_SimplifyPreserveTopology(
                   g0,
                   LEAST(#{TOLERANCE},
                         GREATEST(ST_XMax(g0) - ST_XMin(g0), ST_YMax(g0) - ST_YMin(g0)) / #{resolution}.0)
                 ) AS g
          FROM unwrapped
        )
        SELECT code, ST_AsSVG(g, 0, 4),
               ST_XMin(g), ST_YMin(g), ST_XMax(g), ST_YMax(g)
        FROM shapes
        WHERE g IS NOT NULL AND NOT ST_IsEmpty(g)
      SQL
    end
  end
end
