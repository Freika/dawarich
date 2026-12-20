# frozen_string_literal: true

# A step of Trips::CalculateAllJob. Subclasses set RUN_TOKEN_INDEX, the position
# of run_token in their perform arguments.
class Trips::CalculationStepJob < ApplicationJob
  queue_as :trips

  retry_on Timeout::Error, ActiveRecord::Deadlocked, attempts: 3 do |job, error|
    trip_id = job.arguments.first
    Rails.logger.error("#{job.class.name} retries exhausted trip_id=#{trip_id}: #{error.class}: #{error.message}")
    Trips::CalculateAllJob.tally_completion(trip_id, job.arguments[job.class::RUN_TOKEN_INDEX], error: true)
  end

  discard_on ActiveRecord::RecordNotFound do |job, error|
    trip_id = job.arguments.first
    Rails.logger.warn("#{job.class.name} discarded trip_id=#{trip_id}: #{error.class}: #{error.message}")
    Trips::CalculateAllJob.tally_completion(trip_id, job.arguments[job.class::RUN_TOKEN_INDEX], error: true)
  end

  private

  # The owner is loaded once, so a deletion during the calculation cannot turn
  # it into nil halfway; a soft-deleted owner's trip is discarded like a missing one.
  def find_trip_with_owner(trip_id)
    trip = Trip.find(trip_id)
    return trip if trip.user

    raise ActiveRecord::RecordNotFound.new("Trip #{trip_id} belongs to a deleted user", 'User', 'id', trip.user_id)
  end

  # A merge may have changed the period while the calculation was running.
  def save_for_current_period(trip, run_token)
    saved = Trip.transaction do
      period = Trip.where(id: trip.id).lock.pick(:started_at, :ended_at)
      trip.save! if period == [trip.started_at, trip.ended_at]
    end
    return true if saved

    # Count a deleted trip's step, but never unlock a newer calculation after a merge.
    Trips::CalculateAllJob.tally_completion(trip.id, run_token) unless Trip.exists?(trip.id)
    false
  end

  def broadcast_section(trip, distance_unit, section)
    Turbo::StreamsChannel.broadcast_update_to(
      trip,
      target: "trip_#{section}",
      partial: "trips/#{section}",
      locals: { trip: trip, distance_unit: distance_unit }
    )
  end
end
