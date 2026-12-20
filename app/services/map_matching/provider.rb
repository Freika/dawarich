# frozen_string_literal: true

require 'digest'

module MapMatching
  module Provider
    def self.name
      DawarichSettings.map_matching_provider.to_s
    end

    # Pin queued work to the selected destination without storing its URL in job arguments.
    def self.destination
      endpoint = case name
                 when 'atlas' then DawarichSettings.atlas_url
                 when 'valhalla' then DawarichSettings.valhalla_url
                 else return name
                 end
      "#{name}-#{Digest::SHA256.hexdigest(endpoint.to_s)}"
    end

    def self.configured?
      case name
      when 'valhalla' then DawarichSettings.valhalla_url.present?
      when 'atlas' then DawarichSettings.atlas_url.present?
      when 'chibigeo' then DawarichSettings.map_matching_api_key.present?
      else false
      end
    end

    def self.enabled?
      DawarichSettings.map_matching_enabled? && configured?
    end

    def self.processing_allowed?(user)
      user.present? && (!Flipper.enabled?(:map_matching_shadow_mode) || Flipper.enabled?(:map_matching_sample, user))
    end

    def self.client
      case name
      when 'valhalla' then Valhalla::Client.new
      when 'atlas' then Atlas::Client.new
      when 'chibigeo' then Chibigeo::Client.new
      else raise Atlas::Client::Error.new('Unknown matching provider', code: 'invalid_provider')
      end
    end
  end
end
