# frozen_string_literal: true

# Daily Track Generation Job
#
# Automatically processes new location points for all active/trial users on a regular schedule.
# This job runs on the schedule in config/schedule.yml to generate tracks from newly
# received location data.
#
# Process:
# 1. Iterates through all active or trial users
# 2. Finds new points and recent gaps that aged out of realtime generation
# 3. Fills gaps with the parallel generator, preserving existing tracks
#
# The job leverages the existing parallel track generation infrastructure,
# ensuring consistency with bulk operations while providing automatic daily processing.

class Tracks::DailyGenerationJob < ApplicationJob
  include UserTimezone

  queue_as :tracks

  # A user with no tracks and a history this large is backfill territory, not
  # daily-catch-up territory: without the guard, a wiped tracks table makes
  # start_timestamp fall back to the user's very first point and the daily job
  # rewrites track_id across the entire history (non-HOT updates × every index).
  # Such users are handed to Tracks::ThrottledBackfillJob, which walks the
  # history newest-first at a bounded rate.
  BOOTSTRAP_POINTS_LIMIT = 100_000
  # A point may need a day of later evidence, plus the time until the
  # next scheduled run (every twelve hours).
  RECHECK_WINDOW = 24.hours + 12.hours
  MAX_RECHECK = 7.days

  def perform
    User.active_or_trial.find_each do |user|
      next if user.points_count&.zero?

      process_user_daily_tracks(user)
    rescue StandardError => e
      ExceptionReporter.call(e, "Failed to process daily tracks for user #{user.id}")
    end
  end

  private

  def process_user_daily_tracks(user)
    with_user_timezone(user) do
      last_end = user.tracks.maximum(:end_at)
      start_timestamp = start_timestamp(user, last_end)

      return unless user.points.where(timestamp: start_timestamp..Time.current.to_i).exists?
      return if full_history_rebuild_blocked?(user)

      Tracks::ParallelGeneratorJob.perform_later(
        user.id,
        start_at: Time.zone.at(start_timestamp),
        end_at: Time.current,
        mode: 'daily', untracked_only: last_end.present?
      )
    end
  end

  def full_history_rebuild_blocked?(user)
    # Self-hosted instances rebuild directly: the write-amplification risk this
    # guard mitigates is a shared-database concern, and a self-hoster's history
    # should appear as fast as their own hardware allows.
    return false if DawarichSettings.self_hosted?
    return false if user.tracks.exists?
    # Sized from real rows, capped at the limit: points_count lags bulk
    # imports (upsert_all skips callbacks; the counter is only corrected on a
    # schedule), and a stale low read here would hand the user the very
    # full-history rewrite this guard exists to prevent.
    return false if user.points.limit(BOOTSTRAP_POINTS_LIMIT + 1).count <= BOOTSTRAP_POINTS_LIMIT

    newly_scheduled = Tracks::ThrottledBackfillJob.schedule(user)
    Rails.logger.info(
      "Tracks::DailyGenerationJob: user #{user.id} has no tracks and more than " \
      "#{BOOTSTRAP_POINTS_LIMIT} points; " \
      "throttled backfill #{newly_scheduled ? 'scheduled' : 'already in progress or recently completed'}"
    )

    true
  end

  # After a long stay, a point before the latest track may only now
  # qualify as movement. Include the preceding journey as context when
  # the two most recent trips are separated by more than a day.
  def start_timestamp(user, last_end)
    return user.points.minimum(:timestamp) || 1.week.ago.to_i unless last_end
    return last_end.to_i + 1 if last_end < RECHECK_WINDOW.ago

    previous = user.tracks.order(end_at: :desc).limit(2).pluck(:start_at).min
    from = [[previous, RECHECK_WINDOW.ago].compact.min, MAX_RECHECK.ago].max.to_i
    cutoff = Tracks::IncrementalGenerator::LOOKBACK_HOURS.hours.ago.to_i
    # All fixes can already be claimed by a track that crossed an
    # unrecognised stop. Check assigned fixes as well as orphan points.
    stale = user.points.not_anomaly.route_observations.where(import_id: nil, timestamp: from..cutoff)
    stale.exists? ? from : last_end.to_i + 1
  end
end
