# frozen_string_literal: true

class Api::V1::Tiles::TracksController < ApiController
  include TileCacheable

  # ETag material — bump when Tracks::VectorTileQuery's SQL or its emitted
  # properties change.
  TILE_SCHEMA_VERSION = 9

  private

  def tile_schema_version
    [TILE_SCHEMA_VERSION, polar?, speed_coloring?, display_matched_paths?, map_read_masker.fingerprint]
  end

  def tile_epoch_component
    range = { start_at: cacheable_start_at, end_at: cacheable_end_at }
    [Tracks::Revision.for_user(current_api_user.id, **range), Points::Revision.for_user(current_api_user.id, **range)]
  end

  def tile_query
    options = {
      scope: filtered_tracks,
      z: params[:z],
      x: params[:x],
      y: params[:y],
      privacy_zone_masker: polar? ? map_read_masker : tile_privacy_masker
    }
    if cacheable_range? || params[:import_id].present?
      options[:clip_points_scope] = current_api_user.scoped_points.without_raw_data.not_anomaly
      if cacheable_range?
        options[:clip_start_at] = cacheable_start_at
        options[:clip_end_at] = cacheable_end_at
      end
      options[:clip_import_id] = params[:import_id].presence
    end
    if polar? || !speed_coloring?
      query = polar? ? Tracks::PolarTileQuery : Tracks::VectorTileQuery
      return query.new(**options, use_matched_path: display_matched_paths?)
    end

    Tracks::SpeedVectorTileQuery.new(points_scope: options[:clip_points_scope] || speed_points_scope, **options)
  end

  def polar?
    params[:polar] == 'true'
  end

  def speed_coloring?
    params[:speed_coloring] == 'true'
  end

  def display_matched_paths?
    !speed_coloring? && params[:import_id].blank? && Tracks::DisplayPath.enabled?(current_api_user)
  end

  def filtered_tracks
    scope = current_api_user.scoped_tracks
    if params[:import_id].present?
      track_ids = current_api_user.scoped_points
                                  .where(import_id: params[:import_id])
                                  .where.not(track_id: nil)
                                  .select(:track_id)
      scope = scope.where(id: track_ids)
    end

    return scope unless cacheable_range?

    # Overlap semantics, same as Tracks::IndexQuery: a track clipped by the
    # range edge still renders.
    scope.where('end_at >= ? AND start_at <= ?', Time.zone.at(cacheable_start_at), Time.zone.at(cacheable_end_at))
  end

  def speed_points_scope
    scope = current_api_user.scoped_points
    return scope if params[:import_id].blank?

    scope.where(import_id: params[:import_id])
  end
end
