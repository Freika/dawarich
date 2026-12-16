# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Exploration::RebuildJob do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:dataset) { Exploration::Dataset.create!(version: "job-#{SecureRandom.hex(4)}", completed_at: Time.current) }

  before do
    allow(Exploration::Geography).to receive_messages(current: dataset, install!: dataset)
    Point.insert_all!([{ user_id: user.id, timestamp: 100, lonlat: 'POINT(13.35 52.51)',
                         created_at: Time.current, updated_at: Time.current }])
    described_class.perform_now(user.id)
    Point.insert_all!([{ user_id: user.id, timestamp: 200, lonlat: 'POINT(13.36 52.51)',
                         created_at: Time.current, updated_at: Time.current }])
  end

  it 'leaves a changed history for later when a queued job starts inside the refresh window' do
    expect { described_class.perform_now(user.id) }.not_to change(Exploration::Snapshot, :count)
  end

  it 'rebuilds a changed history once the refresh window has passed' do
    travel(Exploration::State::REFRESH_INTERVAL + 1.minute) do
      expect { described_class.perform_now(user.id) }.to change(Exploration::Snapshot, :count).by(1)
    end
  end

  it 'waits as long as a slow previous rebuild took' do
    snapshot = Exploration::Snapshot.find(Exploration::State.find_by!(user_id: user.id).snapshot_id)
    snapshot.update!(created_at: snapshot.completed_at - 3.hours)

    travel(2.hours) do
      expect { described_class.perform_now(user.id) }.not_to change(Exploration::Snapshot, :count)
    end
    travel(3.hours + 1.minute) do
      expect { described_class.perform_now(user.id) }
        .to(change { Exploration::State.find_by!(user_id: user.id).snapshot_id })
    end
  end
end
