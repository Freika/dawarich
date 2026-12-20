# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Achievements::RefreshCollectionsJob do
  let(:user) { create(:user) }

  before do
    allow(Achievements::CollectionSchedule).to receive(:call)
    clear_enqueued_jobs
  end

  it 'refreshes a dirty collection state for an active user' do
    Achievements::CollectionState.create_or_find_by!(user_id: user.id)

    described_class.perform_now

    expect(Achievements::CollectionSchedule).to have_received(:call).with(user)
  end

  it 'skips collection states whose user was soft-deleted' do
    Achievements::CollectionState.create_or_find_by!(user_id: user.id)
    user.destroy
    allow(Rails.logger).to receive(:error)

    described_class.perform_now

    expect(Achievements::CollectionSchedule).not_to have_received(:call)
    expect(Rails.logger).not_to have_received(:error)
  end
end
