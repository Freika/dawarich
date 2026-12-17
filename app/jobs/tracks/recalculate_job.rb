# frozen_string_literal: true

class Tracks::RecalculateJob < ApplicationJob
  queue_as :tracks

  TRANSIENT_ERRORS = [ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled,
                      ActiveRecord::ConnectionNotEstablished, ActiveRecord::SerializationFailure].freeze

  retry_on(*TRANSIENT_ERRORS, wait: :polynomially_longer, attempts: 3) do |job, error|
    ExceptionReporter.call(error, "Failed to recalculate track #{job.arguments.first} after database retries")
  end

  def perform(track_id)
    track = Track.find_by(id: track_id)
    unless track
      Rails.logger.warn "[Tracks::RecalculateJob] Track #{track_id} not found"
      return
    end

    # A track needs two points to form a path: calculate_path nils the path
    # below that, the presence validation then rejects the save, and the husk
    # would keep rendering its stale geometry forever. Points are nullified on
    # destroy, so a survivor goes back to being an ordinary untracked point.
    # The lock reloads the track, so a concurrent update since it was loaded
    # cannot make the destroy stale, and the count is checked again under it.
    unless route_exists?(track)
      begin
        track.with_lock { track.destroy! unless route_exists?(track) }
      rescue ActiveRecord::RecordNotFound
        nil
      end
      return
    end

    Tracks::Recalculator.call(track)
  rescue *TRANSIENT_ERRORS
    raise
  rescue StandardError => e
    ExceptionReporter.call(e, "Failed to recalculate track #{track_id}")
  end

  private

  def route_exists?(track)
    track.points.not_anomaly.route_observations.limit(2).count == 2
  end
end
