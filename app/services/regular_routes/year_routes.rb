# frozen_string_literal: true

module RegularRoutes
  # A user's regular routes in one calendar year of their own time zone,
  # cached for a day: detection takes seconds for a busy year. The key carries
  # the privacy zone fingerprint, so an edited zone never serves stale routes;
  # visit edits show up within a day.
  class YearRoutes
    def initialize(user, year:, privacy_zone_masker:)
      @user = user
      @year = year
      @privacy_zone_masker = privacy_zone_masker
    end

    def call
      Rails.cache.fetch(cache_key, expires_in: 24.hours) do
        Time.use_zone(user.timezone_or_utc) do
          start = Time.zone.local(year)
          Detector.new(user, from: start, to: start.end_of_year, privacy_zone_masker:).call
        end
      end
    end

    private

    attr_reader :user, :year, :privacy_zone_masker

    def cache_key
      [user.id, 'regular_routes', year, privacy_zone_masker.fingerprint]
    end
  end
end
