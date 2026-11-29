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
    # Detection runs while the Insights page renders, so it must not hold a
    # web thread for longer than this.
    QUERY_TIMEOUT_MS = 15_000
    FAILURE_TTL = 1.hour

    def initialize(user, year:, privacy_zone_masker:)
      @user = user
      @year = year
      @privacy_zone_masker = privacy_zone_masker
    end

    # A database failure (a GEOS topology error, the time limit) leaves the
    # card empty instead of breaking the whole Insights details frame. The
    # empty result is cached for an hour, so a year that always fails is not
    # rerun and reported on every view, and is tried again later.
    def call
      Rails.cache.fetch(cache_key, expires_in: 24.hours) { detect }
    rescue ActiveRecord::StatementInvalid => e
      ExceptionReporter.call(e)
      Rails.cache.write(cache_key, [], expires_in: FAILURE_TTL)
      []
    end

    private

    attr_reader :user, :year, :privacy_zone_masker

    def detect
      connection = ActiveRecord::Base.connection
      connection.transaction(requires_new: true) do
        connection.exec_query("SET LOCAL statement_timeout = #{QUERY_TIMEOUT_MS}", 'RegularRoutes Timeout')
        Time.use_zone(user.timezone_iana) do
          start = Time.zone.local(year)
          Detector.new(user, from: start, to: start.end_of_year, privacy_zone_masker:).call
        end
      end
    end

    def cache_key
      [user.id, 'regular_routes', CACHE_VERSION, year, user.timezone_iana, privacy_zone_masker.fingerprint]
    end
  end
end
