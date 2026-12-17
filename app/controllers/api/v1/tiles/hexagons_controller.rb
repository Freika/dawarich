# frozen_string_literal: true

class Api::V1::Tiles::HexagonsController < ApiController
  include TileCacheable

  private

  def tile_schema_version
    [1, map_read_masker.fingerprint]
  end

  def tile_epoch_component
    Points::Revision.for_user(current_api_user.id, start_at: cacheable_start_at, end_at: cacheable_end_at)
  end

  def tile_query
    scope = current_api_user.scoped_points.not_anomaly.where.not(lonlat: nil)
    scope = scope.where(timestamp: cacheable_start_at..cacheable_end_at) if cacheable_range?
    scope = scope.where(import_id: params[:import_id]) if params[:import_id].present?

    Points::HexagonTileQuery.new(scope: map_read_masker.mask_points(scope),
                                 z: params[:z], x: params[:x], y: params[:y])
  end
end
