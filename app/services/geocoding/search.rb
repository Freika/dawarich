# frozen_string_literal: true

module Geocoding
  class Search
    # Sources that name a provider directly, as opposed to the gem fallback.
    DIRECT_SOURCES = %i[stored env inherited].freeze

    # With a max_wait budget, a lookup the rate limiter cannot grant in time
    # returns nil instead of results — distinct from [] so callers can tell a
    # busy limiter from a genuine empty answer (and avoid caching it).
    def self.call(user:, query:, fallback_to_default: false, max_wait: nil, **options)
      config = Config.for(user)

      case config.source
      # Never the bare Geocoder.search: it resolves its provider from the global
      # config built at boot, which is not authoritative, and would silently fall
      # back to public Nominatim at the rate the operator granted their own server.
      when *DIRECT_SOURCES
        user_mode_search(config, query, options, max_wait: max_wait)
      else
        # The gem default is public Nominatim, which publishes a hard 1 rps
        # policy, so pace it like any other provider.
        return [] unless fallback_to_default

        RateLimiter.throttle(Config.default_fallback, max_wait: max_wait) { Geocoder.search(query, **options) }
      end
    end

    def self.with_config(config:, query:, max_wait: nil, **options)
      return [] unless DIRECT_SOURCES.include?(config.source)
      return [] if config.provider.blank?

      user_mode_search(config, query, options, max_wait: max_wait)
    end

    def self.user_mode_search(config, query, options, max_wait: nil)
      unless required_fields_present?(config)
        Rails.logger.warn("[Geocoding::Search] Skipping lookup: #{config.provider} config is incomplete")
        return []
      end

      geocoder_query = Geocoder::Query.new(
        query,
        options.merge(lookup: Providers.gem_handle(config.provider))
      )
      return [] if geocoder_query.blank?

      # Deliberately after the early returns: a lookup that will not happen
      # must not take a slot other callers are waiting for.
      RateLimiter.throttle(config, max_wait: max_wait) { UserLookup.build(config).search(geocoder_query) }
    end

    def self.required_fields_present?(config)
      return false if Providers.host_required?(config.provider) && config.host.blank?
      return false if Providers.api_key_required?(config.provider) && config.api_key.blank?

      true
    end

    private_class_method :user_mode_search, :required_fields_present?
  end
end
