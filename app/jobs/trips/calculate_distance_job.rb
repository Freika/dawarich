# frozen_string_literal: true

class Trips::CalculateDistanceJob < Trips::CalculationStepJob
  RUN_TOKEN_INDEX = 2

  def perform(trip_id, distance_unit, run_token = nil)
    trip = find_trip_with_owner(trip_id)

    trip.calculate_distance
    return unless save_for_current_period(trip, run_token)

    broadcast_section(trip, distance_unit, 'distance')
    Trips::CalculateAllJob.tally_completion(trip_id, run_token)
  end
end
