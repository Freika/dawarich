# frozen_string_literal: true

class Trips::CalculatePathJob < Trips::CalculationStepJob
  RUN_TOKEN_INDEX = 1

  def perform(trip_id, run_token = nil)
    trip, placeholder_shown = Trip.transaction do
      record = Trip.joins(:user).lock('FOR UPDATE OF trips').find(trip_id)
      blank_path = record.path.blank?
      record.calculate_path
      record.save!
      [record, blank_path]
    end

    Turbo::StreamsChannel.broadcast_refresh_to(trip) if placeholder_shown && trip.path.present?
    Trips::CalculateAllJob.tally_completion(trip_id, run_token)
  end
end
