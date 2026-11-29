# frozen_string_literal: true

module RegularRoutes
  # Finds the routes a user travels again and again within a time window.
  #
  # A trip is the movement between two consecutive stays (visits) at two
  # different places, built from the points recorded in between. Trips between
  # the same two places, in either direction, form a route; a route counts as
  # regular from `min_trips` trips. Its trips are then split into variants that
  # share a corridor (see VariantGrouper); a trip resembling no other trip is
  # only counted, as `unmatched_count`.
  #
  # Users without visit detection get no routes: endpoints come from visits.
  class Detector
    MIN_TRIPS = 5
    # Two stays further apart than this are not one trip: the data has a hole.
    MAX_GAP = 3.hours

    Trip = Data.define(:departed_at, :arrived_at, :distance, :path, :forward)
    Variant = Data.define(:trips, :cohesion)
    # unmatched: trips that resemble no other trip of the route.
    Route = Data.define(:origin_place_id, :destination_place_id, :trip_count, :forward_count,
                        :backward_count, :variants, :unmatched) do
      def unmatched_count = unmatched.size
    end
    Leg = Data.define(:id, :origin_place_id, :destination_place_id, :departed_at, :arrived_at) do
      def pair = [origin_place_id, destination_place_id].sort
    end

    def initialize(user, from:, to:, privacy_zone_masker:, min_trips: MIN_TRIPS,
                   reference_limit: LegPaths::REFERENCE_LIMIT)
      @user = user
      @from = from
      @to = to
      @privacy_zone_masker = privacy_zone_masker
      @min_trips = min_trips
      @reference_limit = reference_limit
    end

    def call
      legs = frequent(candidate_legs)
      measured = LegPaths.new(points, legs, reference_limit:).call
      kept = legs.select { |leg| measured.distances.key?(leg.id) }

      frequent(kept).group_by(&:pair).values
                    .map { |pair_legs| build_route(pair_legs, measured) }
                    .sort_by { |route| -route.trip_count }
    end

    private

    attr_reader :user, :from, :to, :privacy_zone_masker, :min_trips, :reference_limit

    # Consecutive stays are read unmasked, so a stay hidden by a privacy zone
    # still breaks the chain instead of joining its neighbours into a fake trip;
    # legs touching a hidden stay are then dropped. Anchors come from visible
    # stays only, so a place in a zone never lends its name or position.
    def candidate_legs
      stays = user.scoped_visits.where(started_at: (from - MAX_GAP)..to).order(:started_at)
                  .pluck(:id, :place_id, :started_at, :ended_at)
      visible = privacy_zone_masker.mask_visits(user.scoped_visits.where(id: stays.map(&:first))).pluck(:id).to_set
      anchors = PlaceAnchors.new(stays.filter_map { |id, place_id| place_id if visible.include?(id) }.tally).call

      stays.each_cons(2).filter_map.with_index do |((id_a, place_a, _, ended_a), (id_b, place_b, started_b, _)), index|
        place_a = anchors[place_a]
        place_b = anchors[place_b]
        next unless place_a && place_b && place_a != place_b
        next unless visible.include?(id_a) && visible.include?(id_b)
        next unless ended_a >= from && started_b <= to && started_b - ended_a <= MAX_GAP

        Leg.new(id: index, origin_place_id: place_a, destination_place_id: place_b,
                departed_at: ended_a, arrived_at: started_b)
      end
    end

    def frequent(legs)
      legs.group_by(&:pair).values.select { |pair_legs| pair_legs.size >= min_trips }.flatten
    end

    # Deliberately not bounded to the window: LegPaths joins on each leg's time
    # range, which reads points through the timestamp index per leg, and an
    # extra range here made the planner scan the window instead (6x slower).
    def points
      privacy_zone_masker.mask_points(user.scoped_points.not_anomaly)
    end

    def build_route(legs, measured)
      origin = legs.group_by(&:origin_place_id).max_by { |_, directed| directed.size }.first
      destination = legs.first.pair.find { |place_id| place_id != origin }
      trips = legs.to_h { |leg| [leg.id, trip(leg, measured, origin)] }
      references, others = trips.keys.partition { measured.references.include?(it) }
      groups = VariantGrouper.new(references, measured.overlaps).call(others:)
      variants, singles = groups.partition { |group| group.size > 1 }
      forward = trips.values.count(&:forward)

      Route.new(origin_place_id: origin, destination_place_id: destination, trip_count: trips.size,
                forward_count: forward, backward_count: trips.size - forward,
                variants: variants.sort_by { -it.size }.map { |group| variant(group, trips, measured.overlaps) },
                unmatched: singles.flatten.map { trips[it] })
    end

    def trip(leg, measured, origin)
      Trip.new(departed_at: leg.departed_at, arrived_at: leg.arrived_at, distance: measured.distances[leg.id],
               path: measured.paths[leg.id], forward: leg.origin_place_id == origin)
    end

    def variant(group, trips, overlaps)
      inner = group.combination(2).filter_map { |a, b| overlaps[[a, b]] || overlaps[[b, a]] }
      Variant.new(trips: group.map { trips[it] }, cohesion: inner.sum / inner.size)
    end
  end
end
