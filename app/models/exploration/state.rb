# frozen_string_literal: true

class Exploration::State < ApplicationRecord
  self.table_name = 'exploration_states'

  # Live tracking dirties the state continuously; a full-history rebuild runs at
  # most this often unless the dataset changes or nothing is published yet. A
  # rebuild that took longer than this waits as long as it took.
  REFRESH_INTERVAL = 1.hour

  scope :activated, -> { where.not(activated_at: nil) }

  def self.settled_for?(user)
    state = find_by(user_id: user.id)
    state.present? && state.settled?(Exploration::Snapshot.find_by(id: state.snapshot_id))
  end

  def settled?(snapshot)
    return false unless failed_at.nil? && snapshot && snapshot.dataset_id == Exploration::Geography.current&.id &&
                        !snapshot.world_opened_area.nil?
    return true if revision == published_revision

    completed_at = snapshot.completed_at
    completed_at.present? && completed_at > [REFRESH_INTERVAL, (completed_at - snapshot.created_at).seconds].max.ago
  end
end
