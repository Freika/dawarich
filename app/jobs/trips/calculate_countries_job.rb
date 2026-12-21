# frozen_string_literal: true

class Trips::CalculateCountriesJob < Trips::CalculationStepJob
  RUN_TOKEN_INDEX = 2

  def perform(trip_id, distance_unit, run_token = nil)
    trip = find_trip_with_owner(trip_id)

    trip.calculate_countries
    return unless save_for_current_period(trip, run_token)

    broadcast_section(trip, distance_unit, 'countries')
    Trips::CalculateAllJob.tally_completion(trip_id, run_token)
  end
end
