# frozen_string_literal: true

module InstanceSettings
  # Read both integrations from one settings snapshot. Only explicit values
  # can supply a default, so neither service can inherit its own fallback.
  class IntegrationDefaults
    KEYS = %i[map_matching_provider map_matching_api_key atlas_url
              photon_api_host photon_api_key photon_api_use_https].freeze
    ATLAS_PHOTON_PATH = '/api/v1/photon'
    CHIBIGEO = Geocoding::Providers::CHIBIGEO_HOST

    def initialize(overrides = {}, &reader)
      @overrides = overrides
      @reader = reader
      @settings = {}
    end

    def get(key)
      setting = direct(key)
      return setting unless setting.source == :default || inherited_transport?(key)

      fallback = default_for(key)
      return setting if fallback.nil? || fallback == setting.value

      Value.new(key:, value: fallback, source: :inherited, env_var: setting.env_var)
    end

    # A shared URL supplies its own scheme at runtime. The form must still
    # show the environment lock that will apply to a replacement Photon host.
    def for_form(key)
      setting = direct(key)
      setting.pinned? ? setting : get(key)
    end

    def value(key)
      get(key).value
    end

    def automatic_provider
      return 'atlas' if explicit(:atlas_url).present?
      return 'chibigeo' if explicit(:map_matching_api_key).present? || geocoding_key.present?

      'atlas'
    end

    private

    def direct(key)
      @settings[key] ||= begin
        setting = @reader.call(key)
        if @overrides.key?(key) && !setting.pinned?
          value = @overrides[key]
          Value.new(key:, value: value.nil? ? Registry.fetch(key).default : value,
                    source: value.nil? ? :default : :stored, env_var: setting.env_var)
        else
          setting
        end
      end
    end

    def explicit(key)
      setting = direct(key)
      setting.value unless setting.source == :default
    end

    def default_for(key)
      case key
      when :map_matching_provider then automatic_provider
      when :map_matching_api_key then geocoding_key
      when :atlas_url then geocoding_atlas_url
      when :photon_api_host then shared_host
      when :photon_api_key
        explicit(:map_matching_api_key) if chibigeo_host?(value(:photon_api_host))
      when :photon_api_use_https
        shared_host == CHIBIGEO || atlas_uri.is_a?(URI::HTTPS) if shared_host
      end
    end

    def inherited_transport?(key)
      key == :photon_api_use_https && shared_host.present?
    end

    def chibigeo_host?(host)
      [CHIBIGEO, 'app.chibigeo.com:443/v1/photon'].include?(host.to_s.delete_suffix('/'))
    end

    def geocoding_key
      explicit(:photon_api_key) if chibigeo_host?(explicit(:photon_api_host))
    end

    def geocoding_atlas_url
      host = explicit(:photon_api_host).to_s.delete_suffix('/')
      return unless host.end_with?(ATLAS_PHOTON_PATH) && ServiceSettings::GeocodingSchema::HOST_FORMAT.match?(host)

      scheme = direct(:photon_api_use_https).value ? 'https' : 'http'
      "#{scheme}://#{host.delete_suffix(ATLAS_PHOTON_PATH)}"
    end

    def shared_host
      return @shared_host if defined?(@shared_host)

      @shared_host = resolve_shared_host
    end

    def resolve_shared_host
      return unless direct(:geocoding_use_map_matching).value
      return if Geocoding::Config::PROVIDER_KEYS.values.any? { |key| explicit(key).present? }
      return if explicit(:photon_api_key).present?

      case value(:map_matching_provider)
      when 'chibigeo' then CHIBIGEO if explicit(:map_matching_api_key).present?
      when 'atlas'
        return unless atlas_uri

        explicit(:atlas_url).sub(%r{\Ahttps?://}i, '').sub(%r{/+\z}, '') + ATLAS_PHOTON_PATH
      end
    end

    def atlas_uri
      uri = URI.parse(explicit(:atlas_url).to_s)
      uri if uri.is_a?(URI::HTTP) && uri.host.present? && !uri.userinfo && !uri.query && !uri.fragment
    rescue URI::InvalidURIError
      nil
    end
  end
end
