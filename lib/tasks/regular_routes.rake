# frozen_string_literal: true

namespace :regular_routes do
  # Prints a user's regular routes as aggregates only: no places, no coordinates.
  # OUT=path.json also writes every trip's path, for a local map; that file holds
  # location data and must stay on the machine.
  #
  #   rake regular_routes:report USER_ID=1 FROM=2025-05-28 TO=2026-05-28 [OUT=/tmp/routes.json]
  desc 'Report regular routes for one user'
  task report: :environment do
    user = User.find(ENV.fetch('USER_ID'))
    to = ENV['TO'].presence ? Time.zone.parse(ENV['TO']) : Time.current
    from = ENV['FROM'].presence ? Time.zone.parse(ENV['FROM']) : to - 90.days
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    routes = RegularRoutes::Detector.new(user, from:, to:,
                                         privacy_zone_masker: Maps::PrivacyZoneMasker.new(user)).call
    elapsed = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round

    median = ->(values) { values.sort[values.size / 2] }
    puts "user #{user.id}: #{routes.size} regular routes, #{from.to_date}..#{to.to_date}, #{elapsed} ms"
    routes.each_with_index do |route, index|
      puts "route #{index + 1}: #{route.trip_count} trips (#{route.forward_count} there, " \
           "#{route.backward_count} back), #{route.unmatched_count} unmatched"
      route.variants.each_with_index do |variant, variant_index|
        minutes = median.call(variant.trips.map { |trip| ((trip.arrived_at - trip.departed_at) / 60).round })
        km = (median.call(variant.trips.map(&:distance)) / 1000).round(1)
        hour = variant.trips.map { |trip| trip.departed_at.in_time_zone(user.timezone_or_utc).hour }
                      .tally.max_by(&:last).first
        puts "  variant #{variant_index + 1}: #{variant.trips.size} trips, " \
             "cohesion #{(variant.cohesion * 100).round}%, median #{minutes} min / #{km} km, " \
             "most often departs at #{hour}h"
      end
    end

    next unless ENV['OUT']

    export = routes.map do |route|
      route.to_h.merge(variants: route.variants.map { |variant| variant.to_h.merge(trips: variant.trips.map(&:to_h)) },
                       unmatched: route.unmatched.map(&:to_h))
    end
    File.write(ENV['OUT'], JSON.generate(export))
    puts "wrote #{ENV['OUT']}"
  end
end
