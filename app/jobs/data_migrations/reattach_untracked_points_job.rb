# frozen_string_literal: true

class DataMigrations::ReattachUntrackedPointsJob < ApplicationJob
  queue_as :data_migrations

  REPAIR_WINDOW = 12.months
  STAGGER_WINDOW_SECONDS = 3600

  def perform(include_trackless: false)
    floor = REPAIR_WINDOW.ago.to_i
    orphans = Point.where(track_id: nil, timestamp: floor..).where('anomaly IS NOT TRUE')
    orphans = orphans.where(user_id: Track.select(:user_id)) unless include_trackless

    User.active_or_trial.where(id: orphans.select(:user_id)).find_each do |user|
      Tracks::ThrottledBackfillJob.schedule(user, floor_timestamp: floor, force: true,
                                                  wait: rand(1..STAGGER_WINDOW_SECONDS).seconds)
    end
  end
end
