# frozen_string_literal: true

module Achievements
  class CollectionCheckJob < ApplicationJob
    queue_as :achievements

    def perform(user_id, notify: true)
      user = User.find_by(id: user_id)
      return unless user

      unless user.feature_enabled?(:achievements)
        # Release a claim made before the toggle so re-enabling can refresh immediately.
        CollectionState.where(user_id: user_id).update_all(requested_at: nil)
        return
      end

      CollectionChecker.new(user, notify: notify).call
    end
  end
end
