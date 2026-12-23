# frozen_string_literal: true

module Achievements
  class RefreshCollectionsJob < ApplicationJob
    queue_as :achievements

    def perform
      dirty = CollectionState.where('revision <> published_revision OR completed_at IS NULL ' \
                                     'OR published_dataset_id IS DISTINCT FROM ? ' \
                                     'OR timezone_version IS DISTINCT FROM ?',
                                    Exploration::Geography.current&.id, LocationTimezone.version)
      dirty.where(user_id: User.with_feature(:achievements).select(:id)).includes(:user).find_each do |state|
        # Soft-deleted users retain their progress but are hidden by the user scope.
        CollectionSchedule.call(state.user) if state.user
      end
    end
  end
end
