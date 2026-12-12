# frozen_string_literal: true

# Shared MVT tile action: conditional caching, strict range parsing, and
# no-store error handling, extracted mechanically from the points tiles
# controller. Including controllers implement:
#   tile_query            — the query object instance (responds to #call)
#   tile_schema_version   — bumped when that endpoint's SQL/properties change
#   tile_epoch_component  — the domain epoch slice for the requested range
module TileCacheable
  extend ActiveSupport::Concern

  included do
    include SafeTimestampParser
    include TileResponse
  end

  def show
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    # Key clients authenticate by header, so URL-keyed caches need Vary to keep
    # their tiles apart. The web app rides on its session cookie instead; its tile
    # URLs carry the user's cache scope (`u`) for the same reason.
    response.headers['Vary'] = [response.headers['Vary'], 'Authorization'].compact.join(', ')

    # A partial or unparsable range used to fall back to "now"/whole-account in
    # the query: the caller silently got a different window than it asked for,
    # over the one query shape that can never be cached. Asking for no range at
    # all is still a deliberate, deterministic request for everything.
    if range_requested? && !cacheable_range?
      force_uncacheable_response
      return render json: { error: 'Both start_at and end_at must be present and parsable' },
                    status: :bad_request
    end

    if cacheable_range? && own_cache_scope?
      # Must precede fresh_when, or a 304 goes out without Cache-Control.
      expires_in 5.minutes, public: false
      fresh_when(etag: tile_etag, public: false)
      return if performed?
    else
      # No range means an unbounded scan whose content moves as rows arrive.
      # A foreign cache scope is never cached either (see own_cache_scope?).
      force_uncacheable_response
    end

    return head :no_content if tile_privacy_masker.covers_tile?(params[:z], params[:x], params[:y])

    result = tile_query.call

    if result.truncated?
      # Unreachable by construction, except points at their max zoom (one
      # feature per point) — anywhere else firing means a query bug.
      Rails.logger.warn(
        "#{self.class.name} truncated tile #{params[:z]}/#{params[:x]}/#{params[:y]}"
      )
      response.set_header('X-Dawarich-Tile-Truncated', '1')
    end

    # An empty tile is a zero-length bytea — blank only after decoding
    tile = decode_bytea(result.tile)

    return head :no_content if tile.blank?

    send_data tile, type: 'application/vnd.mapbox-vector-tile', disposition: 'inline'
  rescue TileCoordinates::InvalidTileCoordinatesError
    force_uncacheable_response
    render json: { error: 'Invalid tile coordinates' }, status: :bad_request
  rescue ActiveRecord::QueryCanceled
    force_uncacheable_response
    render json: { error: 'Tile query timed out' }, status: :service_unavailable
  rescue Tracks::SpeedVectorTileQuery::FeatureLimitError
    force_uncacheable_response
    render json: { error: 'Too many route segments in this tile. Zoom in or shorten the date range.' },
           status: :service_unavailable
  ensure
    record_tile_metrics(started_at) if started_at
  end

  private

  # Web tile URLs carry the signed-in user's cache scope (`u`), because the
  # session cookie doesn't key the browser cache. A URL without it, or built for
  # another scope (a tab left open across a sign-in switch or a key rotation, a
  # page loaded before an update), is served, but caching it would let the
  # browser hand one account's tiles to another. Key clients are kept apart by
  # Vary: Authorization and need no scope.
  def own_cache_scope?
    return true if params[:u] == current_api_user.client_cache_scope

    api_key.present? && params[:u].blank?
  end

  # Tiles always mask Privacy Zones.
  def map_read_masked?
    true
  end

  def tile_privacy_masker
    @tile_privacy_masker ||= map_read_masker.near_tile(params[:z], params[:x], params[:y])
  end

  def tile_etag
    [
      tile_schema_version,
      current_api_user.id,
      tile_epoch_component,
      # Date-truncated: the raw LITE_DATA_WINDOW.ago moves per request and
      # would make every Lite ETag unique.
      current_api_user.data_window_start&.to_date,
      params[:z], params[:x], params[:y],
      cacheable_start_at, cacheable_end_at, params[:import_id].presence
    ]
  end

  def range_requested?
    params[:start_at].present? || params[:end_at].present?
  end

  # A reversed range parses fine but can never match a row, so without this it
  # would be cached — an empty tile served under max-age for a live account.
  def cacheable_range?
    cacheable_start_at.present? && cacheable_end_at.present? &&
      cacheable_start_at <= cacheable_end_at
  end

  def cacheable_start_at
    @cacheable_start_at ||= strict_timestamp(params[:start_at])
  end

  def cacheable_end_at
    @cacheable_end_at ||= strict_timestamp(params[:end_at])
  end
end
