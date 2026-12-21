# frozen_string_literal: true

module Trips
  module Detection
    module Policy
      AWAY_DISTANCE_M = 50_000
      NIGHT_HOUR = 3
      ROAD_JOIN_WINDOW = 24.hours
      DEFAULT_MAX_DAYS = 90
      MAX_DAYS_RANGE = (1..365)
      HOME_RADIUS_FLOOR_M = 500
    end
  end
end
