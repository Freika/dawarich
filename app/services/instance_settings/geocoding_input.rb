# frozen_string_literal: true

module InstanceSettings
  class GeocodingInput
    HOST_KEYS = %i[photon_api_host nominatim_api_host].freeze
    # Photon takes an ISO-639-1 code, or "default" for names in the local language.
    LANGUAGE_FORMAT = /\A(?:[a-z]{2}|default)\z/

    attr_reader :values, :errors

    def initialize(values)
      @values = values.dup
      @errors = []

      normalize_photon_transport
      normalize_hosts
      validate_hosts
      normalize_language
      validate_language
      drop_previous_key
      validate_photon_credentials
    end

    def valid?
      errors.empty?
    end

    private

    def normalize_photon_transport
      return unless values.key?(:photon_api_host)
      return if Resolver.pinned?(:photon_api_use_https)

      host = values[:photon_api_host].to_s.strip
      if host.blank?
        # Saving an unrelated field must not copy a shared URL's scheme.
        values.delete(:photon_api_use_https) if Resolver.get(:photon_api_host).inherited?
      elsif host.match?(%r{\Ahttps://}i) ||
            (!values.key?(:photon_api_use_https) && DawarichSettings.photon_https_only_host?)
        values[:photon_api_use_https] = true
      end
    end

    def normalize_hosts
      HOST_KEYS.each do |key|
        next unless values[key].is_a?(String)

        values[key] = values[key].strip.downcase.sub(%r{\Ahttps?://}, '').sub(%r{/+\z}, '')
      end
    end

    def validate_hosts
      invalid = HOST_KEYS.any? do |key|
        values[key].present? && !values[key].match?(ServiceSettings::GeocodingSchema::HOST_FORMAT)
      end
      errors << I18n.t('admin.settings.update.host_invalid') if invalid
    end

    def normalize_language
      return unless values[:photon_api_language].is_a?(String)

      values[:photon_api_language] = values[:photon_api_language].strip.downcase
    end

    def validate_language
      return unless values.key?(:photon_api_language)
      return if values[:photon_api_language].to_s.match?(LANGUAGE_FORMAT)

      errors << I18n.t('admin.settings.update.language_invalid')
    end

    def drop_previous_key
      return unless values.key?(:photon_api_host)
      return if Resolver.pinned?(:photon_api_key)

      previous = Resolver.get(:photon_api_host)
      return if previous.pinned?

      changed = previous.stored? && previous.value != photon_host && !values.key?(:photon_api_key)
      return unless Geocoding::Providers.komoot?('photon', photon_host) || changed

      values[:photon_api_key] = nil
    end

    def validate_photon_credentials
      return unless values.keys.intersect?(%i[photon_api_host photon_api_key]) || clearing_shared_key?

      settings = Resolver.integrations(values)
      host = settings.value(:photon_api_host)
      if host.blank? && values[:photon_api_key].present? && !Resolver.pinned?(:photon_api_key)
        errors << I18n.t('admin.settings.update.photon_key_needs_host')
      elsif Geocoding::Providers.chibigeo?('photon', host) && settings.value(:photon_api_key).blank?
        errors << I18n.t('admin.settings.update.chibigeo_key_required')
      end
    end

    def clearing_shared_key?
      values.key?(:map_matching_api_key) && values[:map_matching_api_key].blank? &&
        Resolver.get(:photon_api_key).inherited?
    end

    def photon_host
      values.key?(:photon_api_host) ? values[:photon_api_host] : Resolver.value(:photon_api_host)
    end
  end
end
