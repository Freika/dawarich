# frozen_string_literal: true

class Exploration::RebuildJob < ApplicationJob
  queue_as :low_priority

  def perform(user_id, on_demand: false)
    user = User.find_by(id: user_id)
    return unless user

    unless on_demand || Exploration::Schedule.background_refresh?(user)
      Exploration::State.where(user_id: user_id).update_all(requested_at: nil)
      return
    end

    # A job queued during a long rebuild must not start another one right after it.
    return if Exploration::State.settled_for?(user)

    Exploration::Rebuild.new(user).call
  end
end
