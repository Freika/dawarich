# frozen_string_literal: true

class Api::V1::DigestsController < ApiController
  before_action :vary_by_api_credentials, only: :show
  before_action :authenticate_active_api_user!, only: %i[create destroy]

  def index
    digests = current_api_user.digests.yearly.generation_ready.order(year: :desc)
    available_years = Users::Digests::YearPolicy.generatable_years(current_api_user) - digests.pluck(:year)

    render json: Api::DigestListSerializer.new(digests: digests, available_years: available_years).call
  end

  def show
    digest = current_api_user.digests.yearly.generation_ready.find_by!(year: params[:year])

    return unless stale?(last_modified: digest.updated_at.utc)

    expires_in 1.hour, public: false
    render json: Api::DigestDetailSerializer.new(digest, distance_unit: distance_unit).call
  end

  def create
    year = params[:year].to_i

    unless Users::Digests::YearPolicy.generatable?(year, user: current_api_user)
      render json: { error: I18n.t('controllers.api.v1.digests.invalid_year') }, status: :unprocessable_entity
      return
    end

    if current_api_user.digests.yearly.generation_ready.exists?(year: year)
      render json: { error: I18n.t('controllers.api.v1.digests.digest_already_exists') }, status: :conflict
      return
    end

    Users::Digests::RequestYear.new(current_api_user, year).call
    render json: { message: I18n.t('controllers.api.v1.digests.digest_for_year_is_being_generated', year: year) },
           status: :accepted
  end

  def destroy
    digest = current_api_user.digests.yearly.find_by!(year: params[:year])
    digest.destroy!
    head :no_content
  end

  private

  def distance_unit
    params[:distance_unit].presence || current_api_user.safe_settings.distance_unit || 'km'
  end
end
