# frozen_string_literal: true

class Settings::Update
  include UrlValidatable

  CONNECTION_FIELDS = {
    **Integrations::LocationSource::CONNECTION_FIELDS,
    'immich' => %w[immich_url immich_api_key immich_skip_ssl_verification],
    'photoprism' => %w[photoprism_url photoprism_api_key photoprism_skip_ssl_verification],
    'airtrail' => %w[airtrail_url airtrail_api_key airtrail_skip_ssl_verification],
    'teslamate' => %w[teslamate_url teslamate_username teslamate_password teslamate_api_token
                      teslamate_skip_ssl_verification]
  }.freeze

  attr_reader :user, :settings_params, :refresh_photos_cache

  def initialize(user, settings_params, refresh_photos_cache: false, connection_action: nil, service: nil)
    @user = user
    @settings_params = settings_params
    @refresh_photos_cache = refresh_photos_cache
    @connection_action = connection_action
    @service = service
    @connection_results = {}
  end

  def call
    unless user.settings.is_a?(Hash)
      return { success: false, notices: [], alerts: [I18n.t('services.settings.update.failed')] }
    end

    existing_settings = user.safe_settings.settings
    params_hash = cast_boolean_params(settings_params)
    if Integrations::LocationSource::CLIENTS.key?(@service)
      config = Integrations::LocationSource.new(@service, existing_settings, params_hash)
      return { success: false, notices: [], alerts: [I18n.t('services.settings.update.failed')] } unless config.valid?

      params_hash = config.attributes
    end
    reset_teslamate_checkpoint(params_hash, existing_settings)
    updated_settings = existing_settings.merge(params_hash)

    services = CONNECTION_FIELDS.filter_map do |name, keys|
      name if name == @service || keys.intersect?(params_hash.keys)
    end
    services.each do |service|
      key = "#{service}_url"
      next if updated_settings[key].blank?

      validate_integration_url!(updated_settings[key])
    rescue UrlValidatable::BlockedUrlError => e
      return {
        success: false,
        notices: [],
        alerts: [I18n.t('services.settings.update.not_allowed', setting: key.humanize, message: e.message)]
      }
    end

    test_notices = []
    alerts = []
    statuses = {}
    # It belongs to the previous server; a successful test below reads the new one.
    statuses['immich_external_url'] = nil if settings_changed?(existing_settings, updated_settings, %w[immich_url])
    services.each do |service|
      did_change = settings_changed?(existing_settings, updated_settings, CONNECTION_FIELDS.fetch(service))
      if @connection_action == 'save'
        statuses["#{service}_connection_status"] = nil if did_change
      elsif did_change || (@service == service && @connection_action.present?)
        if (client = Integrations::LocationSource::CLIENTS[service])
          record_result(service, client.new(updated_settings).test, test_notices, alerts, statuses)
        else
          send("test_#{service}_connection", updated_settings, test_notices, alerts, statuses)
        end
      end
    end
    if @connection_action == 'test'
      return { success: true, notices: [], alerts: [], connection_results: @connection_results }
    end

    saved = user.with_lock do
      current = user.settings
      next false unless current.is_a?(Hash)
      next false if config && !config.current?(current)

      user.update(settings: current.merge(params_hash).merge(statuses))
    end
    return { success: false, notices: [], alerts: [I18n.t('services.settings.update.failed')] } unless saved

    notices = [I18n.t('services.settings.update.updated')]

    if refresh_photos_cache
      Photos::CacheCleaner.new(user).call
      notices << I18n.t('services.settings.update.photo_cache_refreshed')
    end

    { success: true, notices: notices + test_notices, alerts: alerts, connection_results: @connection_results }
  end

  private

  BOOLEAN_KEYS = %w[immich_skip_ssl_verification photoprism_skip_ssl_verification
                    airtrail_skip_ssl_verification teslamate_skip_ssl_verification].freeze

  def cast_boolean_params(params)
    params.to_h.tap do |h|
      BOOLEAN_KEYS.each do |key|
        h[key] = ActiveModel::Type::Boolean.new.cast(h[key]) if h.key?(key)
      end
    end
  end

  def settings_changed?(existing_settings, updated_settings, keys)
    keys.any? { |key| existing_settings[key] != updated_settings[key] }
  end

  def reset_teslamate_checkpoint(params, existing_settings)
    return unless params.key?('teslamate_url')
    return if params['teslamate_url'] == existing_settings['teslamate_url']

    params['teslamate_last_synced_at'] = nil
    params['teslamate_last_synced_url'] = nil
    params['teslamate_processing_pending'] = false
    params['teslamate_processing_pending_url'] = nil
  end

  def test_immich_connection(updated_settings, notices, alerts, statuses)
    result = Immich::ConnectionTester.new(
      updated_settings['immich_url'],
      updated_settings['immich_api_key'],
      skip_ssl_verification: updated_settings['immich_skip_ssl_verification']
    ).call
    record_result('immich', result, notices, alerts, statuses)
    return if @connection_action == 'test' || !result[:success]

    statuses['immich_external_url'] = Immich::ExternalDomain.new(
      updated_settings['immich_url'],
      updated_settings['immich_api_key'],
      skip_ssl_verification: updated_settings['immich_skip_ssl_verification'],
      known: statuses.fetch('immich_external_url', updated_settings['immich_external_url'])
    ).call
  end

  def test_photoprism_connection(updated_settings, notices, alerts, statuses)
    result = Photoprism::ConnectionTester.new(
      updated_settings['photoprism_url'],
      updated_settings['photoprism_api_key'],
      skip_ssl_verification: updated_settings['photoprism_skip_ssl_verification']
    ).call
    record_result('photoprism', result, notices, alerts, statuses)
  end

  def test_airtrail_connection(updated_settings, notices, alerts, statuses)
    result = AirTrail::ConnectionTester.new(
      updated_settings['airtrail_url'],
      updated_settings['airtrail_api_key'],
      skip_ssl_verification: updated_settings['airtrail_skip_ssl_verification']
    ).call
    record_result('airtrail', result, notices, alerts, statuses)
  end

  def test_teslamate_connection(updated_settings, notices, alerts, statuses)
    result = TeslaMate::ConnectionTester.new(
      updated_settings['teslamate_url'],
      username: updated_settings['teslamate_username'],
      password: updated_settings['teslamate_password'],
      api_token: updated_settings['teslamate_api_token'],
      skip_ssl_verification: updated_settings['teslamate_skip_ssl_verification']
    ).call
    record_result('teslamate', result, notices, alerts, statuses)
  end

  def record_result(service, result, notices, alerts, statuses)
    @connection_results[service] = { success: result[:success], reason: result[:reason] || 'check_settings' }
    if result[:success]
      notices << result[:message] if result[:message]
    elsif result[:error]
      alerts << result[:error]
    end
    statuses["#{service}_connection_status"] = result[:success] ? 'ok' : 'failed'
  end
end
