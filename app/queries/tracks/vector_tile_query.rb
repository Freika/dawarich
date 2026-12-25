# frozen_string_literal: true

class Tracks::VectorTileQuery
  include TileCoordinates

  Result = Struct.new(:tile, :feature_count, :limit, keyword_init: true) do
    def truncated?
      feature_count >= limit
    end
  end

  EXTENT = 4096
  BUFFER = 256
  # Candidate rows must cover the ST_AsMVTGeom buffer, or lines clip at tile seams
  MARGIN = (BUFFER.to_f / EXTENT)
  LAYER_NAME = 'tracks'
  TILE_PIXELS = 512
  WEB_MERCATOR_WORLD = 40_075_016.685578488
  # Bounds the per-query cost (VectorTileTimeout, ENV-overridable);
  # PgBouncer-safe because SET LOCAL runs inside an explicit transaction
  # (same pattern as Points::VectorTileQuery).
  # Above any plausible tracks-in-one-tile count. The benchmark proved 2,000 is
  # REACHABLE (a 3,400-track city account puts ~2,900 in its home tile), so the
  # guard sits an order of magnitude above the densest measured case.
  TRACKS_PER_TILE_LIMIT = 20_000
  # At and above this zoom the simplify call is skipped entirely — ST_AsMVTGeom's
  # extent quantization is the only reduction (running DP with tolerance 0 would
  # still pay the full pass for nothing). Plain ST_Simplify, NOT
  # PreserveTopology: real tracks self-cross, and the topology variant refuses
  # to drop those vertices — benchmark measured 781 KB vs 110 KB on the dense
  # z8 tile for identical visual output. A sub-pixel track collapsing to
  # nothing at coarse zoom is correct, matching the points quantization.
  SIMPLIFY_SKIP_ZOOM = 14

  # rubocop:disable Naming/MethodParameterName
  def initialize(scope:, z:, x:, y:, privacy_zone_masker:, clip_points_scope: nil, clip_import_id: nil,
                 clip_start_at: nil, clip_end_at: nil, use_matched_path: false)
    @scope = scope
    @privacy_zone_masker = privacy_zone_masker
    @clip_points_scope = clip_points_scope
    @clip_import_id = clip_import_id
    @clip_start_at = clip_start_at&.to_i
    @clip_end_at = clip_end_at&.to_i
    @use_matched_path = use_matched_path
    @z = parse_integer(z)
    @x = parse_integer(x)
    @y = parse_integer(y)
  end
  # rubocop:enable Naming/MethodParameterName

  def call
    validate_tile_coordinates!

    row = with_statement_timeout { |conn| conn.select_one(tile_sql) }

    Result.new(
      tile: row['tile'],
      feature_count: row['feature_count'].to_i,
      limit: tile_feature_limit
    )
  end

  # The features the tile is built from, for specs and diagnostics.
  def feature_rows
    validate_tile_coordinates!

    with_statement_timeout { |conn| conn.select_all(rows_sql).to_a }
  end

  private

  def tile_feature_limit
    TRACKS_PER_TILE_LIMIT
  end

  attr_reader :scope, :z, :x, :y

  # z/x/y are validated Integers and every other interpolated value is program-
  # computed — the only user-influenced SQL is the tile_scope relation.
  def tile_sql
    <<~SQL.squish
      #{with_clauses}
      SELECT #{sanitized_mvt_call} AS tile, COUNT(*) AS feature_count
      FROM features
      WHERE geom IS NOT NULL
    SQL
  end

  def rows_sql
    <<~SQL.squish
      #{with_clauses}
      SELECT * FROM features WHERE geom IS NOT NULL
    SQL
  end

  def sanitized_mvt_call
    Track.sanitize_sql_array(["ST_AsMVT(features.*, ?, #{EXTENT}, 'geom')", LAYER_NAME])
  end

  def with_clauses
    return clipped_with_clauses if @clip_points_scope
    return displayed_with_clauses if @use_matched_path

    <<~SQL
      WITH features AS (
        SELECT #{property_columns},
          #{mvt_geom_expression} AS geom
        FROM (#{tile_scope.to_sql}) AS tracks
        WHERE #{tile_intersects('tracks.original_path')}
        LIMIT #{TRACKS_PER_TILE_LIMIT}
      )
    SQL
  end

  def displayed_with_clauses
    <<~SQL
      WITH features AS (
        SELECT * FROM (
          SELECT #{property_columns},
            #{mvt_geom_expression('tracks.matched_path')} AS geom
          FROM (#{tile_scope.to_sql}) AS tracks
          WHERE #{matched_path_predicate}
            AND #{tile_intersects('tracks.matched_path')}
          UNION ALL
          SELECT #{property_columns},
            #{mvt_geom_expression} AS geom
          FROM (#{tile_scope.to_sql}) AS tracks
          WHERE #{original_path_predicate}
            AND #{tile_intersects('tracks.original_path')}
        ) AS display_features
        LIMIT #{TRACKS_PER_TILE_LIMIT}
      )
    SQL
  end

  def matched_path_predicate
    statuses = Track.map_matching_statuses.values_at('matched', 'partial').join(', ')
    <<~SQL.squish
      tracks.matched_path IS NOT NULL AND tracks.map_matching_input_digest IS NOT NULL
      AND tracks.map_matching_status IN (#{statuses})
    SQL
  end

  def original_path_predicate
    statuses = Track.map_matching_statuses.values_at('matched', 'partial').join(', ')
    <<~SQL.squish
      (tracks.matched_path IS NULL OR tracks.map_matching_input_digest IS NULL
      OR tracks.map_matching_status IS NULL OR tracks.map_matching_status NOT IN (#{statuses}))
    SQL
  end

  def clipped_with_clauses
    path = match_whole_tracks? ? 'tracks.display_path' : 'tracks.original_path'
    <<~SQL
      WITH #{candidates_cte}, features AS (
        SELECT #{property_columns}, #{mvt_geom_expression(path)} AS geom
        FROM candidates AS tracks
        WHERE NOT tracks.clipped
        UNION ALL
        SELECT #{clipped_property_columns},
          #{mvt_geom_expression('clipped_path.path')} AS geom
        FROM candidates AS tracks
        JOIN LATERAL (#{point_geometry_query.path_sql(track_id_sql: 'tracks.id')}) AS clipped_path
          ON clipped_path.path IS NOT NULL
        WHERE tracks.clipped
          AND #{tile_intersects('clipped_path.path')}
        LIMIT #{TRACKS_PER_TILE_LIMIT}
      )
    SQL
  end

  def match_whole_tracks?
    @use_matched_path && !@clip_import_id && @clip_start_at && @clip_end_at
  end

  # Keep both spatial indexes usable. A matched path can cross a different tile
  # from its source, but only recorded points can represent a clipped range.
  def display_candidates_cte
    <<~SQL
      candidates AS MATERIALIZED (
        SELECT tracks.*, false AS clipped, tracks.matched_path AS display_path
        FROM (#{tile_scope.to_sql}) AS tracks
        WHERE #{matched_path_predicate} AND NOT (#{clipped_track_predicate})
          AND #{tile_intersects('tracks.matched_path')}
        UNION ALL
        SELECT tracks.*, #{clipped_track_predicate} AS clipped, tracks.original_path AS display_path
        FROM (#{tile_scope.to_sql}) AS tracks
        WHERE (#{original_path_predicate} OR (#{clipped_track_predicate}))
          AND #{tile_intersects('tracks.original_path')}
      )
    SQL
  end

  def candidates_cte
    return display_candidates_cte if match_whole_tracks?

    <<~SQL
      candidates AS MATERIALIZED (
        SELECT tracks.*, #{clipped_track_predicate} AS clipped
        FROM (#{tile_scope.to_sql}) AS tracks
        WHERE #{tile_intersects('tracks.original_path')}
      )
    SQL
  end

  def clipped_track_predicate
    return 'false' unless @clip_points_scope
    return 'true' if @clip_import_id || !(@clip_start_at && @clip_end_at)

    <<~SQL.squish
      (EXTRACT(EPOCH FROM tracks.start_at) < #{@clip_start_at}
        OR EXTRACT(EPOCH FROM tracks.end_at) > #{@clip_end_at})
      AND EXISTS (SELECT 1 FROM points WHERE points.track_id = tracks.id)
    SQL
  end

  def point_geometry_query
    @point_geometry_query ||= Tracks::PointGeometryQuery.new(
      points_scope: @clip_points_scope, import_id: @clip_import_id,
      start_at: @clip_start_at, end_at: @clip_end_at
    )
  end

  # The exact scalar property set (keys AND types) of
  # Tracks::GeojsonSerializer#base_properties + dominant_mode fields, so JS
  # click/popup/animation flows are source-agnostic. mode_timeline/segments are
  # arrays — MVT cannot carry them; the segments flow fetches by id instead.
  def property_columns
    <<~SQL.squish
      tracks.id AS id,
      #{Track.sanitize_sql_array(['? AS color', Tracks::GeojsonSerializer::DEFAULT_COLOR])},
      to_char(tracks.start_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS start_at,
      to_char(tracks.end_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS end_at,
      EXTRACT(EPOCH FROM tracks.start_at)::bigint AS start_timestamp,
      EXTRACT(EPOCH FROM tracks.end_at)::bigint AS end_timestamp,
      tracks.lock_version AS revision,
      tracks.distance AS distance,
      tracks.avg_speed AS avg_speed,
      tracks.duration AS duration,
      #{mode_case_expression} AS dominant_mode,
      #{emoji_case_expression} AS dominant_mode_emoji
    SQL
  end

  def clipped_property_columns
    <<~SQL.squish
      tracks.id AS id,
      #{Track.sanitize_sql_array(['? AS color', Tracks::GeojsonSerializer::DEFAULT_COLOR])},
      to_char(to_timestamp(clipped_path.start_timestamp) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS start_at,
      to_char(to_timestamp(clipped_path.end_timestamp) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS end_at,
      clipped_path.start_timestamp,
      clipped_path.end_timestamp,
      tracks.lock_version AS revision,
      ROUND(ST_Length(clipped_path.path::geography))::bigint AS distance,
      CASE WHEN clipped_path.end_timestamp > clipped_path.start_timestamp THEN
        ST_Length(clipped_path.path::geography) * 3.6 /
          (clipped_path.end_timestamp - clipped_path.start_timestamp)
      ELSE 0 END AS avg_speed,
      clipped_path.end_timestamp - clipped_path.start_timestamp AS duration,
      #{mode_case_expression} AS dominant_mode,
      #{emoji_case_expression} AS dominant_mode_emoji
    SQL
  end

  def mode_case_expression
    whens = Track::TRANSPORTATION_MODES.map do |name, value|
      Track.sanitize_sql_array(['WHEN ? THEN ?', value, name.to_s])
    end
    "CASE tracks.dominant_mode #{whens.join(' ')} ELSE 'unknown' END"
  end

  def emoji_case_expression
    whens = Track::TRANSPORTATION_MODES.map do |name, value|
      emoji = Tracks::GeojsonSerializer::MODE_EMOJIS.fetch(name.to_s, '❓')
      Track.sanitize_sql_array(['WHEN ? THEN ?', value, emoji])
    end
    "CASE tracks.dominant_mode #{whens.join(' ')} ELSE '❓' END"
  end

  def mvt_geom_expression(geometry = 'tracks.original_path')
    "ST_AsMVTGeom(#{simplified_geom(privacy_clip(geometry))}, " \
      "ST_TileEnvelope(#{z}, #{x}, #{y}), #{EXTENT}, #{BUFFER}, true)"
  end

  def privacy_clip(geometry)
    return geometry unless @privacy_zone_masker.any?

    "(CASE WHEN #{@privacy_zone_masker.touches_sql(geometry)} " \
      "THEN #{@privacy_zone_masker.clip_sql(geometry)} ELSE #{geometry} END)"
  end

  def simplified_geom(geometry)
    geom = "ST_Transform(#{GreatCircleSql.split_antimeridian(GreatCircleSql.densified(geometry))}, 3857)"
    return geom if z >= SIMPLIFY_SKIP_ZOOM

    "ST_Simplify(#{geom}, #{simplify_tolerance})"
  end

  # One display pixel in meters at this zoom (Task 8 benchmark tunes the
  # variant and value; ST_AsMVTGeom's quantization handles the rest).
  def simplify_tolerance
    WEB_MERCATOR_WORLD / (1 << z) / TILE_PIXELS
  end

  def tile_intersects(path)
    GreatCircleSql.intersects(path, "ST_Transform(#{margined_envelope}, 4326)", arc: GreatCircleSql.flight('tracks'))
  end

  def margined_envelope
    "ST_TileEnvelope(#{z}, #{x}, #{y}, margin => #{MARGIN})"
  end

  def tile_scope
    scope.except(:select, :order, :includes, :preload, :eager_load)
         .select(:id, :start_at, :end_at, :distance, :avg_speed, :duration,
                 :dominant_mode, :original_path, :matched_path, :map_matching_status,
                 :map_matching_input_digest, :lock_version)
  end

  def with_statement_timeout(&)
    VectorTileTimeout.within(Track.connection, 'TracksVectorTileQuery', &)
  end
end
