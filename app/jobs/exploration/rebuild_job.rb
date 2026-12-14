# frozen_string_literal: true

class Exploration::RebuildJob < ApplicationJob
  queue_as :low_priority

  def perform(user_id)
    user = User.find_by(id: user_id)
    # A job queued during a long rebuild must not start another one right after it.
    return if user.nil? || Exploration::State.settled_for?(user)

    Exploration::Rebuild.new(user).call
  end
end
