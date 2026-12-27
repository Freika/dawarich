# frozen_string_literal: true

class Api::V1::Immich::EnrichController < ApiController
  before_action :require_pro_api!

  def scan
    options = params.permit(:start_date, :end_date, :tolerance).to_h.compact.symbolize_keys
    return head :bad_request if options.values.any? { |value| value.to_s.bytesize > 64 }

    options[:tolerance] = options[:tolerance].to_s.to_i if options.key?(:tolerance)
    scan_id = Immich::EnrichScanJob.start(current_api_user.id, **options)
    return render json: { scan_id: }, status: :accepted if scan_id

    render json: { error: I18n.t('services.immich.enrich_scan.busy') }, status: :too_many_requests
  rescue ActiveJob::EnqueueError
    render json: { error: I18n.t('services.immich.enrich_scan.failed_to_fetch_photos_from_immich') },
           status: :service_unavailable
  end

  def scan_status
    response.headers['Cache-Control'] = 'no-store'
    result = Immich::EnrichScanJob.status(current_api_user.id, params[:scan_id])
    return head :not_found unless result
    return render json: { scan_id: params[:scan_id] }, status: :accepted if result == :pending

    render json: result
  end

  def create
    result = Immich::EnrichPhotos.new(current_api_user, permitted_assets).call

    render json: result
  end

  private

  def permitted_assets
    (params[:assets] || []).map do |asset|
      asset.permit(:immich_asset_id, :latitude, :longitude).to_h
    end
  end
end
