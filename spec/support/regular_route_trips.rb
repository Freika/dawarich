# frozen_string_literal: true

# Builds what RegularRoutes::Detector reads as one trip: a stay at `origin`,
# a fix every ~100 m along `waypoints`, and a stay at `destination` that
# starts `gap` after the first one ends.
module RegularRouteTrips
  def regular_trip(user, origin, destination, departed_at:, waypoints:, gap: 20.minutes)
    arrived_at = departed_at + gap
    create(:visit, user:, place: origin, started_at: departed_at - 1.hour, ended_at: departed_at, duration: 3600)
    create(:visit, user:, place: destination, started_at: arrived_at, ended_at: arrived_at + 1.hour, duration: 3600)
    fixes = densify_route(waypoints)
    fixes.each_with_index do |(lon, lat), index|
      timestamp = departed_at.to_i + (index * (arrived_at - departed_at) / (fixes.size - 1)).to_i
      create(:point, user:, longitude: lon, latitude: lat, timestamp:)
    end
  end

  def densify_route(waypoints)
    waypoints.each_cons(2).flat_map do |(lon_a, lat_a), (lon_b, lat_b)|
      steps = 30
      (0...steps).map { |k| [lon_a + ((lon_b - lon_a) * k / steps), lat_a + ((lat_b - lat_a) * k / steps)] }
    end + [waypoints.last]
  end
end

RSpec.configure do |config|
  config.include RegularRouteTrips, :regular_routes
end
