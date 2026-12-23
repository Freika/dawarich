# frozen_string_literal: true

class ApiController < ApplicationController
  content_security_policy false

  include DefaultDateTimePreferences

  skip_before_action :verify_authenticity_token
  before_action :set_version_header
  before_action :authenticate_api_key
  before_action :reject_pending_payment!
  after_action :set_rate_limit_headers

  rescue_from ActiveRecord::RecordNotFound, with: :record_not_found

  private

  # API payloads are a machine contract, not UI copy. Clients send their device
  # `Accept-Language`, which would otherwise translate every error and message
  # string and break anyone matching on them.
  def switch_locale(&block)
    I18n.with_locale(I18n.default_locale, &block)
  end

  def time_zone_owner
    current_api_user
  end

  def record_not_found
    render json: { error: I18n.t('controllers.api.record_not_found') }, status: :not_found
  end

  def set_version_header
    authenticated = current_api_user.present?
    message = "Hey, I'm alive#{authenticated ? ' and authenticated' : ''}!"

    response.set_header('X-Dawarich-Response', message)
    response.set_header('X-Dawarich-Version', APP_VERSION)
  end

  # Private browser caches survive sign-out. Cacheable URLs can be shared by
  # different sessions or API clients, including on conditional requests.
  def vary_by_api_credentials
    response.headers['Vary'] = [response.headers['Vary'], 'Cookie', 'Authorization'].compact.join(', ')
  end

  def authenticate_api_key
    return head :unauthorized unless current_api_user

    true
  end

  # Users in :pending_payment have signed up but not yet completed checkout
  # (mobile OAuth flow). Block all API access except the auth endpoints
  # (which skip this filter via Api::V1::Auth::BaseController) and the
  # destroy endpoint (which skips this filter explicitly).
  def reject_pending_payment!
    return unless current_api_user&.pending_payment?

    render json: {
      error: 'payment_required',
      message: I18n.t('controllers.api.complete_your_subscription_to_continue'),
      resume_url: upgrade_url_for(current_api_user)
    }, status: :payment_required
  end

  def require_pro_api!
    return unless current_api_user # auth already handled by authenticate_api_key
    return if current_api_user.full_access?

    render json: {
      error: 'pro_plan_required',
      message: I18n.t('controllers.api.this_feature_requires_a_pro_plan'),
      upgrade_url: upgrade_url_for(current_api_user)
    }, status: :forbidden
  end

  def require_write_api!
    return unless current_api_user # auth already handled by authenticate_api_key
    return if current_api_user.full_access?

    render json: {
      error: 'write_api_restricted',
      message: I18n.t('controllers.api.write_api_access_requires_a_pro_plan_your_data_was'),
      upgrade_url: upgrade_url_for(current_api_user)
    }, status: :forbidden
  end

  # API clients authenticate with an api_key rather than a session, so the plan
  # check has to look at current_api_user instead of current_user.
  def ensure_family_feature_available!
    return unless current_api_user # auth already handled by authenticate_api_key
    return if DawarichSettings.family_feature_available_for?(current_api_user)

    unless current_api_user.feature_enabled?(:family)
      return render json: {
        error: 'feature_disabled',
        message: I18n.t('controllers.application.feature_disabled_in_settings')
      }, status: :forbidden
    end

    render json: {
      error: 'family_plan_required',
      message: I18n.t('controllers.application.family_plan_required'),
      upgrade_url: upgrade_url_for(current_api_user)
    }, status: :forbidden
  end

  def distance_unit
    params[:distance_unit].presence || current_api_user.safe_settings.distance_unit || 'km'
  end

  def set_pagination_headers(collection, with_total: false)
    response.set_header('X-Current-Page', collection.current_page.to_s)
    response.set_header('X-Total-Pages', collection.total_pages.to_s)
    response.set_header('X-Total-Count', collection.total_count.to_s) if with_total
  end

  # Applies the 12-month plan window to any point relation.
  # Use this when scoping points that don't start from user.points (e.g. track.points).
  def apply_plan_scope(relation, user = current_api_user)
    window_start = user&.data_window_start
    return relation unless window_start

    relation.where('timestamp >= ?', window_start.to_i)
  end

  # Map reads mask Privacy Zones when the client asks; endpoints that always
  # mask override this.
  def map_read_masked?
    ActiveModel::Type::Boolean.new.cast(params[:mask_privacy_zones]) == true
  end

  def map_read_masker
    @map_read_masker ||=
      map_read_masked? ? Maps::PrivacyZoneMasker.new(current_api_user) : Maps::PrivacyZoneMasker.none
  end

  def upgrade_url_for(user)
    return nil if DawarichSettings.self_hosted?

    "#{MANAGER_URL}/auth/dawarich?token=#{user.generate_subscription_token}"
  end

  def authenticate_active_api_user!
    if current_api_user.nil?
      render json: { error: I18n.t('controllers.api.user_account_is_not_active_or_has_been_deleted') },
             status: :unauthorized

      return false
    end

    return true if current_api_user.in_good_standing?

    error = if current_api_user.inactive?
              I18n.t('controllers.api.user_account_is_not_active')
            else
              I18n.t('controllers.api.user_subscription_is_not_active')
            end
    render json: { error: error }, status: :unauthorized

    false
  end

  # External clients authenticate with their API key. The web app sends no key
  # and rides on the browser's sign-in session instead, so the key is never
  # rendered into a page. A request that carries a key is judged by the key
  # alone: a wrong key is a 401, never a fall-through to the session.
  def current_api_user
    return @current_api_user if defined?(@current_api_user)

    @current_api_user = if params.key?(:api_key) || request.headers['Authorization'].to_s.match?(/\ABearer\b/i)
                          key = api_key
                          User.find_by(api_key: key) if key.is_a?(String) && key.present?
                        else
                          session_api_user
                        end
  end

  # A cookie travels with any request the browser makes, so a session counts
  # only for reads or for writes that prove they came from our own pages
  # (the X-CSRF-Token header). A forged write is treated as unauthenticated.
  # A refused write from a signed-in browser is logged with Rails' reason, as
  # an Origin mismatch behind a misconfigured proxy otherwise looks like a
  # lost session.
  def session_api_user
    return current_user if verified_request?

    Rails.logger.warn("API session write refused: #{unverified_request_warning_message}") if current_user
    nil
  end

  def api_key
    params.fetch(:api_key) { extract_bearer_token }
  end

  def extract_bearer_token
    header = request.headers['Authorization'].to_s
    match = header.match(/\ABearer\s+(\S+)\z/i)
    match && match[1]
  end

  def validate_params
    missing_params = required_params.select { |param| params[param].blank? }

    if missing_params.any?
      render json: {
        error: I18n.t('controllers.api.missing_required_parameters_join', parameters: missing_params.join(', '))
      }, status: :bad_request and return
    end

    params.permit(*required_params)
  end

  def required_params
    []
  end

  def validate_points_limit
    limit_exceeded = PointsLimitExceeded.new(current_api_user).call

    render json: { error: I18n.t('controllers.api.points_limit_exceeded') }, status: :unauthorized if limit_exceeded
  end

  def set_rate_limit_headers
    return unless current_api_user
    return if DawarichSettings.self_hosted?

    throttle_data = request.env['rack.attack.throttle_data']&.dig('api/token')
    return unless throttle_data

    limit = throttle_data[:limit]
    count = throttle_data[:count]
    period = throttle_data[:period]
    now = Time.zone.now.to_i

    response.set_header('X-RateLimit-Limit', limit.to_s)
    response.set_header('X-RateLimit-Remaining', [limit - count, 0].max.to_s)
    response.set_header('X-RateLimit-Reset', (now + (period - (now % period))).to_s)
  end
end
