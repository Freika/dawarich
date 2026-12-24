# frozen_string_literal: true

require 'uri'

module InstanceSettings
  class MapMatchingInput
    KEYS = %i[map_matching_provider map_matching_api_key atlas_url valhalla_url map_matching_enabled].freeze

    attr_reader :values, :errors

    def initialize(values)
      @values = values.dup
      @errors = []
      return unless values.keys.intersect?(KEYS) || editing_shared_connection?

      %i[atlas_url valhalla_url].each { |key| normalize_url(key) }
      @settings = Resolver.integrations(@values)
      validate_provider
      validate_enabled_configuration
    end

    def valid?
      errors.empty?
    end

    private

    def editing_shared_connection?
      values.keys.intersect?(%i[photon_api_host photon_api_key photon_api_use_https]) &&
        MapMatching::Provider.enabled?
    end

    def normalize_url(key)
      return unless values.key?(key)

      raw = values[key].to_s.strip
      values[key] = raw.presence&.sub(%r{/+\z}, '')
      return if values[key].blank?

      uri = URI.parse(values[key])
      return if uri.is_a?(URI::HTTP) && uri.host.present? && !uri.userinfo && !uri.query && !uri.fragment

      errors << I18n.t("admin.settings.update.#{key}_invalid")
    rescue URI::InvalidURIError
      errors << I18n.t("admin.settings.update.#{key}_invalid")
    end

    def setting(key)
      @settings.value(key)
    end

    def validate_provider
      return if %w[atlas chibigeo valhalla].include?(setting(:map_matching_provider))

      errors << I18n.t('admin.settings.update.map_matching_provider_invalid')
    end

    def validate_enabled_configuration
      return unless setting(:map_matching_enabled)

      key = case setting(:map_matching_provider)
            when 'atlas' then :atlas_url
            when 'valhalla' then :valhalla_url
            when 'chibigeo' then :map_matching_api_key
            else return
            end
      errors << I18n.t("admin.settings.update.#{key}_required") if setting(key).blank?
    end
  end
end
