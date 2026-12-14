# frozen_string_literal: true

module RegularRoutesHelper
  CARD_LIMIT = 5
  # Other ways drawn on a route's map besides the usual one.
  MAP_DETOUR_LIMIT = 12

  # usual_line: the trip the usual way formed around (none when every trip
  # took its own way); detour_lines: trips that went another way; ends: the
  # origin and destination places as [lon, lat].
  RouteRow = Data.define(:origin, :destination, :trip_count, :minutes, :distance, :days, :there_hour,
                         :back_hour, :usual_share, :variant_count, :last_date, :usual_line, :detour_lines,
                         :ends)

  def regular_route_rows(routes, distance_unit:)
    routes = routes.first(CARD_LIMIT)
    # Masked here too: the cache key follows zone edits, not a place moved into one.
    places = current_privacy_zone_masker.mask_places(
      current_user.places.where(id: routes.flat_map { [it.origin_place_id, it.destination_place_id] })
    )
    names = places.pluck(:id, :name).to_h
    spots = places.pluck(:id, Arel.sql('ST_X(places.lonlat::geometry)'), Arel.sql('ST_Y(places.lonlat::geometry)'))
                  .to_h { |id, lon, lat| [id, [lon, lat]] }
    # An anchor is the most visited place near a location, not always the one
    # marked as home, so a home within the anchor radius counts.
    homes = places.where(
      'EXISTS (SELECT 1 FROM homes JOIN places home_places ON home_places.id = homes.place_id ' \
      'WHERE homes.user_id = places.user_id AND ST_DWithin(home_places.lonlat, places.lonlat, ?))',
      RegularRoutes::PlaceAnchors::RADIUS_METERS
    ).pluck(:id).to_set
    # Cached routes can outlive a place deleted or merged since.
    routes.select { names.key?(it.origin_place_id) && names.key?(it.destination_place_id) }
          .map { |route| home_first(regular_route_row(route, names, spots, distance_unit), route, homes) }
  end

  private

  def regular_route_row(route, names, spots, distance_unit)
    main = route.variants.first
    trips = route.variants.flat_map(&:trips) + route.unmatched
    usual = main ? main.trips : trips
    detours = route.variants.drop(1).flat_map(&:trips) + route.unmatched
    RouteRow.new(
      origin: names[route.origin_place_id], destination: names[route.destination_place_id],
      trip_count: route.trip_count, minutes: median(usual.map { trip_minutes(it) }),
      distance: Stat.convert_distance(median(usual.map(&:distance)), distance_unit).round(1),
      days: weekday_label(trips), there_hour: usual_hour(trips.select(&:forward)),
      back_hour: usual_hour(trips.reject(&:forward)), usual_share: main ? main.trips.size : 0,
      variant_count: route.variants.size,
      last_date: trips.map(&:departed_at).max.in_time_zone(current_user.timezone_iana).to_date,
      usual_line: main ? path_coordinates(main.trips.first) : [],
      detour_lines: detours.first(MAP_DETOUR_LIMIT).map { path_coordinates(it) },
      ends: [spots[route.origin_place_id], spots[route.destination_place_id]].compact
    )
  end

  def path_coordinates(trip)
    JSON.parse(trip.path)['coordinates']
  end

  # A route reads from home outward: "Home ⇄ Work", there in the morning.
  def home_first(row, route, homes)
    return row unless homes.include?(route.destination_place_id) && !homes.include?(route.origin_place_id)

    row.with(origin: row.destination, destination: row.origin, there_hour: row.back_hour, back_hour: row.there_hour,
             ends: row.ends.reverse)
  end

  def trip_minutes(trip) = ((trip.arrived_at - trip.departed_at) / 60).round

  def median(values) = values.sort[values.size / 2]

  def usual_hour(trips)
    return if trips.empty?

    trips.map { it.departed_at.in_time_zone(current_user.timezone_iana).hour }.tally.max_by(&:last).first
  end

  def weekday_label(trips)
    weekdays = trips.count { !it.departed_at.in_time_zone(current_user.timezone_iana).on_weekend? }
    share = weekdays.fdiv(trips.size)
    return t('insights.regular_routes.days.weekdays') if share >= 0.8
    return t('insights.regular_routes.days.weekends') if share <= 0.2

    t('insights.regular_routes.days.any_day')
  end
end
