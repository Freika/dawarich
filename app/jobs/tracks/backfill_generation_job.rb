# frozen_string_literal: true

class Tracks::BackfillGenerationJob < ApplicationJob
  queue_as :tracks

  def perform(user_id)
    incoming_ids = []
    range = Tracks::BackfillScheduler.pop_range(user_id) { |ids| incoming_ids = ids }
    return if range.nil?

    earliest, latest = range
    window_start = Tracks::IncrementalGenerator::LOOKBACK_HOURS.hours.ago

    job = Tracks::ParallelGeneratorJob.perform_later(
      user_id,
      start_at: Time.zone.at(earliest).beginning_of_day,
      end_at: [Time.zone.at(latest).end_of_day, window_start].min,
      mode: :bulk,
      untracked_only: true, incoming_ids:
    )
    raise ActiveJob::EnqueueError unless job
  rescue StandardError => e
    Tracks::BackfillScheduler.new(user_id, range).call(incoming_ids:) if range
    ExceptionReporter.call(e, "Failed to schedule backfill track generation for user #{user_id}")
  end
end
