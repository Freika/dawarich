# frozen_string_literal: true

class Settings::ApiKeysController < ApplicationController
  layout 'api_key'
  before_action :authenticate_user!
  before_action :protect_response, :set_key_owner
  rate_limit to: 5, within: 1.minute, only: :create, by: -> { current_user.id }

  helper_method :recent_provider_login?

  def show; end

  def create
    if current_user.oauth_user?
      return render :show, status: :forbidden unless recent_provider_login?

      user_session.delete('api_key_login_at')
    elsif !current_user.valid_password?(params[:current_password].to_s)
      flash.now[:alert] = t('controllers.settings.two_factor.incorrect_password')
      return render :show, status: :unprocessable_content
    end

    response.headers['Referrer-Policy'] = 'no-referrer'
    render :reveal
  end

  def reauthenticate
    return head :forbidden unless current_user.oauth_user?

    sign_out(:user)
    store_location_for(:user, settings_api_key_path(user_id: params[:user_id]))
    redirect_to new_user_session_path, status: :see_other
  end

  private

  def set_key_owner
    @key_owner = current_user
    return if params[:user_id].blank?
    return head :forbidden unless DawarichSettings.self_hosted? && current_user.admin?

    @key_owner = User.find(params.expect(:user_id))
  end

  def recent_provider_login?
    user_session['api_key_login_at'].to_i > 5.minutes.ago.to_i
  end

  def protect_response
    response.headers['Cache-Control'] = 'no-store'
    response.headers['Referrer-Policy'] = 'same-origin'
    response.headers['Content-Security-Policy'] =
      "default-src 'none'; style-src 'self'; font-src 'self'; img-src 'self' data:; " \
      "form-action 'self'; base-uri 'none'; frame-ancestors 'none'"
  end
end
