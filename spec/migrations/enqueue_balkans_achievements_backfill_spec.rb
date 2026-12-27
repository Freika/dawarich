# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261212120000_enqueue_balkans_achievements_backfill.rb')

RSpec.describe EnqueueBalkansAchievementsBackfill do
  subject(:migration) { described_class.new }

  it 'silently checks all eligible users, including those with current exploration' do
    expect { migration.up }.to have_enqueued_job(Achievements::BulkCheckJob).with(notify: false)
  end

  it 'awards the Balkans to a user who visited all eight countries, without a notification or reveal' do
    user = create(:user)
    create(:point, user:)
    earned = Achievements::Registry.find('thematic_balkans_v1').region_codes.index_with { '2025-06-01T10:00:00Z' }
    version = Achievements::RegionSetChecker::CALCULATION_VERSION
    state = { 'earned' => earned, 'calculation_version' => version }
    progress = create(:achievement_progress, user:, achievement_key: 'exploration', state:)

    perform_enqueued_jobs { migration.up }

    expect(progress.reload.state).to eq(state)

    expect(user.user_achievements.pluck(:achievement_key)).to include('thematic_balkans_v1')
    expect(user.notifications).to be_empty
    expect(user.achievement_unlock_events).to be_empty
  end

  it 'keeps upgrades available when the background queue is unreachable' do
    allow(Achievements::BulkCheckJob).to receive(:perform_later).and_raise(RedisClient::CannotConnectError)

    expect { migration.up }.not_to raise_error
  end

  it 'does not enqueue a second fleet check when replayed' do
    2.times { migration.up }

    expect(enqueued_jobs.count { |job| job[:job] == Achievements::BulkCheckJob }).to eq(1)
  end

  it 'can retry the enqueue after a queue failure' do
    allow(Achievements::BulkCheckJob).to receive(:perform_later).and_raise(RedisClient::CannotConnectError)
    migration.up
    allow(Achievements::BulkCheckJob).to receive(:perform_later).and_call_original

    expect { migration.up }.to have_enqueued_job(Achievements::BulkCheckJob)
  end
end
