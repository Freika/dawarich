# frozen_string_literal: true

module MapMatching
  module Chibigeo
    # The key is scoped to this fixed public origin, never to ATLAS_URL.
    class Client < Atlas::Client
      BASE_URL = 'https://app.chibigeo.com'
      PROBE_SHAPE = [{ lat: 52.5163, lon: 13.3777 }, { lat: 52.517, lon: 13.381 }].freeze

      def initialize(api_key: DawarichSettings.map_matching_api_key)
        @api_key = api_key.to_s.strip
        super(base_url: BASE_URL, allow_private: false)
      end

      # Public /v1/health is only liveness. Test the actual authenticated
      # capability; one successful connection test costs one matching request.
      def health
        result = map_match(shape: PROBE_SHAPE, mode: 'pedestrian')
        decision = QualityPolicy.call(geometry: result.geometry, stats: result.stats, input_point_count: 2)
        malformed! unless decision.accepted? &&
                          result.stats.fetch('matched', 0).to_i + result.stats.fetch('interpolated', 0).to_i >= 2

        { status: 'ok', routing: 'up' }
      end

      private

      def path_for(action)
        "/v1/#{action}"
      end

      def request_headers(method)
        headers = super.merge('User-Agent' => 'Dawarich/MapMatching (+https://dawarich.app)')
        return headers unless method == :post

        raise ProviderError.new('ChibiGeo API key is missing', code: 'missing_api_key') if @api_key.blank?

        headers.merge('X-Api-Key' => @api_key)
      end

      def handle_response(response)
        status = response.code.to_i
        if [401, 403].include?(status)
          raise ProviderError.new('ChibiGeo authentication failed', code: 'authentication_failed', status:)
        end
        if status == 429 && quota_exceeded?(response.body)
          raise ProviderError.new('ChibiGeo account quota is exhausted', code: 'quota_exceeded', status:)
        end

        super
      end

      def quota_exceeded?(body)
        payload = JSON.parse(body.to_s)
        payload.is_a?(Hash) && %w[limit_exceeded quota_exceeded].include?(payload['error'])
      rescue JSON::ParserError, TypeError
        false
      end
    end
  end
end
