# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Achievements::RefreshCollectionsJob do
  it 'skips a soft-deleted owner and refreshes the next dirty collection' do
    deleted = create(:user)
    active = create(:user)
    [deleted, active].each { |user| Achievements::CollectionState.for_user!(user.id) }
    deleted.mark_as_deleted!
    allow(Achievements::CollectionSchedule).to receive(:call).and_call_original
    clear_enqueued_jobs

    expect { described_class.perform_now }
      .to have_enqueued_job(Achievements::CollectionCheckJob).with(active.id, notify: true)

    expect(Achievements::CollectionSchedule).to have_received(:call).once
    expect(Achievements::CollectionState.where(user_id: deleted.id)).to exist
  end
end
