# frozen_string_literal: true

class VisitSuggestingJob < ApplicationJob
  include UserTimezone

  queue_as :visit_suggesting
  sidekiq_options retry: false

  retry_on(*Visits::Suggest::DATABASE_UNAVAILABLE, wait: :polynomially_longer, attempts: 4)

  DEADLOCK_DELAYS = [30.seconds, 2.minutes, 10.minutes].freeze

  # Passing timespan of more than 3 years somehow results in duplicated Places
  def perform(user_id:, start_at:, end_at:, release_debounce: true, deadlock_attempt: 0)
    release_debounce_key(user_id) if release_debounce

    user = find_user_or_skip(user_id) || return

    return unless user.safe_settings.visits_suggestions_enabled?

    with_user_timezone(user) do
      start_time = parse_date(start_at)
      end_time = parse_date(end_at)

      # Create one-day chunks
      current_time = start_time
      while current_time < end_time
        chunk_end = [current_time + 1.day, end_time].min
        suggest_day(user, current_time, chunk_end, deadlock_attempt)
        current_time += 1.day
      end
    end
  end

  private

  # Defer only the failed day after SmartDetect exhausts its own retries.
  # A long import can then continue without replaying successful days.
  def suggest_day(user, start_at, end_at, attempt)
    suggestion = Visits::Suggest.new(user, start_at:, end_at:)
    suggestion.call
  rescue ActiveRecord::Deadlocked => e
    return suggestion.report_failure(e) unless DEADLOCK_DELAYS[attempt]

    enqueue_day_retry(suggestion, start_at, end_at, attempt)
  end

  def enqueue_day_retry(suggestion, start_at, end_at, attempt)
    job = self.class.set(wait: DEADLOCK_DELAYS.fetch(attempt)).perform_later(
      user_id: suggestion.user.id, start_at:, end_at:, release_debounce: false, deadlock_attempt: attempt + 1
    )
    raise ActiveJob::EnqueueError, 'Could not enqueue visit detection retry' unless job
  rescue StandardError => e
    suggestion.report_failure(e)
  end

  # retry: false means a transient Redis blip here would otherwise drop the whole run.
  def release_debounce_key(user_id)
    Visits::RealtimeDebouncer.new(user_id).clear
  rescue StandardError => e
    Rails.logger.warn("[VisitSuggestingJob] debounce key release failed user_id=#{user_id}: #{e.class}: #{e.message}")
  end

  def parse_date(date)
    date.is_a?(String) ? Time.zone.parse(date) : date.to_datetime
  end
end
