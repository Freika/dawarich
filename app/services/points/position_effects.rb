# frozen_string_literal: true

# Both coordinate editors commit before scheduling these independent updates.
# The interactive editor already rebuilt its track under lock.
class Points::PositionEffects
  def initialize(user, point)
    @user = user
    @point = point
  end

  def call(rebuild_track:, &publish)
    run('publish') { Points::TileEpoch.bump(user.id, timestamps: [point.timestamp]) }
    run('publish', &publish) if publish
    run('track') { Tracks::RecalculateJob.perform_later(point.track_id) } if rebuild_track && point.track_id
    run('stats') do
      time = Time.zone.at(point.timestamp).in_time_zone(user.timezone_iana)
      Stats::CalculatingJob.perform_later(user.id, time.year, time.month)
    end
    run('achievements') { Achievements::CheckJob.schedule(user.id, oldest_timestamp: point.timestamp) }
    run('geocoding') { point.async_reverse_geocode(force: true) }
  end

  private

  attr_reader :user, :point

  def run(operation)
    yield
  rescue StandardError => e
    report_failure(operation, e)
  end

  def report_failure(operation, error)
    Rails.logger.error("event=point_move.post_commit_failed operation=#{operation} error_class=#{error.class}")
    ActiveSupport::Notifications.instrument('point_move.post_commit_failure', operation:)
    Yabeda.dawarich_map.post_commit_failures_total.increment({ operation: operation })
    ExceptionReporter.call(error, "Failed #{operation} for committed map edit")
  rescue StandardError => e
    Rails.logger.warn("event=point_move.reporting_failed error_class=#{e.class}")
  end
end
