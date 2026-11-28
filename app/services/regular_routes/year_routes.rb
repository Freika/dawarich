# frozen_string_literal: true

module RegularRoutes
  # A user's regular routes in one calendar year of their own time zone,
  # cached for a day: detection takes seconds for a busy year. The key carries
  # the privacy zone fingerprint, so an edited zone never serves stale routes;
  # visit edits show up within a day.
  class YearRoutes
    # Bump when Route, Variant or Trip change shape: entries are Marshal'd Data
    # objects, and loading one with other members raises instead of missing.
    CACHE_VERSION = 1

    def initialize(user, year:, privacy_zone_masker:)
      @user = user
      @year = year
      @privacy_zone_masker = privacy_zone_masker
    end

    # A database failure (a GEOS topology error, a timeout) leaves the card
    # empty instead of breaking the whole Insights details frame; nothing is
    # cached, so the next view tries again.
    def call
      Rails.cache.fetch(cache_key, expires_in: 24.hours) do
        Time.use_zone(user.timezone_iana) do
          start = Time.zone.local(year)
          Detector.new(user, from: start, to: start.end_of_year, privacy_zone_masker:).call
        end
      end
    rescue ActiveRecord::StatementInvalid => e
      ExceptionReporter.call(e)
      []
    end

    private

    attr_reader :user, :year, :privacy_zone_masker

    def cache_key
      [user.id, 'regular_routes', CACHE_VERSION, year, user.timezone_iana, privacy_zone_masker.fingerprint]
    end
  end
end
