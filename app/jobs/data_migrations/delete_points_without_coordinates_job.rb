# frozen_string_literal: true

# Imports used to store points without coordinates, which make the
# points API fail. Imports now skip them; this removes the ones already stored.
# Per user, so each delete walks only that user's part of the
# (user_id, timestamp, lonlat) index instead of the whole points table. On the
# low-priority queue, so the pass over that index never delays imports.
class DataMigrations::DeletePointsWithoutCoordinatesJob < ApplicationJob
  queue_as :low_priority

  def perform(user_id = nil)
    return fan_out if user_id.nil?

    deleted = Point.where(user_id:, lonlat: nil).delete_all
    Rails.logger.info("[DataMigrations::DeletePointsWithoutCoordinates] user_id=#{user_id} deleted=#{deleted}")
  end

  private

  def fan_out
    ActiveJob.perform_all_later(User.pluck(:id).map { self.class.new(it) })
  end
end
