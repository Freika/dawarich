# frozen_string_literal: true

require 'digest'

module MapMatching
  module Provider
    Selection = Data.define(:name, :endpoint) do
      def destination
        return name unless %w[atlas valhalla].include?(name)

        "#{name}-#{Digest::SHA256.hexdigest(endpoint.to_s)}"
      end

      def configured?
        name == 'chibigeo' ? DawarichSettings.map_matching_api_key.present? : endpoint.present?
      end

      def enabled?
        DawarichSettings.map_matching_enabled? && configured?
      end

      def client
        case name
        when 'valhalla' then Valhalla::Client.new(base_url: endpoint)
        when 'atlas' then Atlas::Client.new(base_url: endpoint)
        when 'chibigeo' then Chibigeo::Client.new
        else raise Atlas::Client::Error.new('Unknown matching provider', code: 'invalid_provider')
        end
      end
    end

    class << self
      delegate :configured?, :enabled?, :destination, :client, to: :current

      def name
        DawarichSettings.map_matching_provider.to_s
      end

      def current
        selected = name
        endpoint = case selected
                   when 'atlas' then DawarichSettings.atlas_url
                   when 'valhalla' then DawarichSettings.valhalla_url
                   end
        Selection.new(selected, endpoint)
      end

      def processing_allowed?(user)
        user.present? && (!Flipper.enabled?(:map_matching_shadow_mode) || Flipper.enabled?(:map_matching_sample, user))
      end
    end
  end
end
