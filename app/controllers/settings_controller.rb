# frozen_string_literal: true

class SettingsController < ApplicationController
  before_action :authenticate_user!

  CHANGELOG_DECISIONS = %w[granted declined].freeze
  PRODUCT_ANALYTICS_DECISIONS = { 'granted' => true, 'declined' => false }.freeze
  THEMES = %w[light dark].freeze

  def theme
    return head :unprocessable_entity unless THEMES.include?(params[:theme])

    current_user.update(theme: params[:theme])

    redirect_back(fallback_location: root_path)
  end

  def changelog_consent
    decision = params[:decision].to_s
    return head :unprocessable_entity unless CHANGELOG_DECISIONS.include?(decision)

    current_user.update!(changelog_consent: decision)

    respond_to do |format|
      format.turbo_stream
      format.html { redirect_back(fallback_location: root_path) }
    end
  end

  # A full page load follows, so the Rybbit script appears or goes with it.
  def product_analytics_consent
    return head :not_found if DawarichSettings.self_hosted?

    consent = PRODUCT_ANALYTICS_DECISIONS[params[:decision].to_s]
    return head :unprocessable_content if consent.nil?

    current_user.update!(product_analytics_consent_attributes(consent))
    redirect_back(fallback_location: root_path, status: :see_other)
  end

  def generate_api_key
    current_user.update(api_key: SecureRandom.hex(32))

    redirect_back(fallback_location: root_path)
  end

  private

  def product_analytics_consent_attributes(consent)
    return { product_analytics_consent: true, product_analytics_consented_at: Time.current } if consent

    attributes = { product_analytics_consent: false }
    attributes[:product_analytics_revoked_at] = Time.current if current_user.product_analytics_consent
    attributes
  end
end
