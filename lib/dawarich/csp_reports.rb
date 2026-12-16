# frozen_string_literal: true

module Dawarich
  # Reports may contain private URLs, query strings and script excerpts. Parse
  # a bounded body outside controller params and count only known directives.
  class CspReports
    MAX_BYTES = 16.kilobytes
    DIRECTIVES = %w[
      base-uri connect-src default-src font-src form-action frame-ancestors frame-src img-src
      manifest-src media-src object-src script-src script-src-attr script-src-elem style-src
      style-src-attr style-src-elem worker-src
    ].freeze

    def self.call(env)
      request = Rack::Request.new(env)
      return [415, {}, []] unless request.media_type == 'application/csp-report'

      body = request.body.read(MAX_BYTES + 1).to_s
      return [413, {}, []] if body.bytesize > MAX_BYTES

      payload = JSON.parse(body, max_nesting: 4)
      report = payload['csp-report'] if payload.is_a?(Hash)
      directive = report['effective-directive'] if report.is_a?(Hash)
      Yabeda.dawarich_csp.violations_total.increment({ directive: directive }) if DIRECTIVES.include?(directive)

      [204, {}, []]
    rescue JSON::ParserError
      [400, {}, []]
    end
  end
end
