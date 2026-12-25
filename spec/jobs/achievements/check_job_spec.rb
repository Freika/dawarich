# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Achievements::CheckJob do
  let(:user) { create(:user) }

  before do
    clear_achievement_checks(user.id)
  end

  def with_current_progress
    version = Achievements::RegionSetChecker::CALCULATION_VERSION
    create(:achievement_progress, user: user, achievement_key: Achievements::Progress::EXPLORATION_KEY,
                                  state: { 'calculation_version' => version })
  end

  it 'runs the checker for the user' do
    checker = instance_double(Achievements::RegionSetChecker, call: nil)
    allow(Achievements::RegionSetChecker).to receive(:new)
      .with(user, notify: false, oldest_timestamp: nil).and_return(checker)

    described_class.perform_now(user.id, notify: false)

    expect(checker).to have_received(:call)
  end

  it 'forwards the oldest timestamp to the checker' do
    with_current_progress
    checker = instance_double(Achievements::RegionSetChecker, call: nil)
    allow(Achievements::RegionSetChecker).to receive(:new)
      .with(user, notify: true, oldest_timestamp: 123).and_return(checker)

    described_class.perform_now(user.id, oldest_timestamp: 123)

    expect(checker).to have_received(:call)
  end

  it 'keeps a user first computation silent' do
    checker = instance_double(Achievements::RegionSetChecker, call: nil)
    allow(Achievements::RegionSetChecker).to receive(:new)
      .with(user, notify: false, oldest_timestamp: nil).and_return(checker)

    described_class.perform_now(user.id)

    expect(checker).to have_received(:call)
  end

  it 'retains pending changes until both boundary tables have been seeded' do
    create(:point, user:, timestamp: 100)
    create(:country)
    described_class.defer(user.id, oldest_timestamp: 100)
    described_class.perform_now(user.id)
    expect(described_class.pending_timestamps(user.id)).to eq([100])

    create(:region)
    described_class.perform_now(user.id)
    expect(described_class.pending_timestamps(user.id)).to be_empty
  end

  it 'discards a cancelled check and keeps the pending timestamps for the next run' do
    with_current_progress
    described_class.defer(user.id, oldest_timestamp: 123)
    checker = instance_double(Achievements::RegionSetChecker)
    allow(checker).to receive(:call).and_raise(ActiveRecord::QueryCanceled, 'statement timeout')
    allow(Achievements::RegionSetChecker).to receive(:new).and_return(checker)

    expect { described_class.perform_now(user.id) }.not_to raise_error
    expect(described_class.pending_timestamps(user.id)).to eq([123])
  end

  it 'skips users who turned achievements off and releases the debounce lock' do
    described_class.schedule(user.id, oldest_timestamp: 123)
    expect(Sidekiq.redis { |redis| redis.exists(described_class.lock_key(user.id)) }).to eq(1)
    expect(described_class.pending_timestamps(user.id)).to eq([123])

    user.update!(settings: { 'achievements_enabled' => false })
    allow(Achievements::RegionSetChecker).to receive(:new)
    described_class.perform_now(user.id)

    expect(Achievements::RegionSetChecker).not_to have_received(:new)
    expect(Sidekiq.redis { |redis| redis.exists(described_class.lock_key(user.id)) }).to eq(0)
    expect(described_class.pending_members(user.id)).to be_empty
  end

  it 'takes back the given awards before checking, so only a complete set earns them again' do
    create(:country)
    create(:region)
    create(:point, user:, longitude: 13.4, latitude: 52.5, timestamp: 1_767_225_600)
    france = create(:user_achievement, user:, achievement_key: 'country_fr')
    germany = create(:user_achievement, user:, achievement_key: 'country_de')

    described_class.perform_now(user.id, notify: false, revoke: ['country_fr'])

    expect(UserAchievement.exists?(france.id)).to be(false)
    expect(UserAchievement.exists?(germany.id)).to be(true)
  end

  it 'keeps the given awards when nothing was recalculated' do
    with_current_progress
    award = create(:user_achievement, user:, achievement_key: 'country_fr')

    described_class.perform_now(user.id, notify: false, revoke: ['country_fr'])

    expect(UserAchievement.exists?(award.id)).to be(true)
  end

  it 'does nothing for a missing user' do
    expect { described_class.perform_now(-1) }.not_to raise_error
  end

  it 'computes even if a legacy installation left its flag disabled' do
    Flipper.disable(:achievements)
    create(:country)
    create(:region)
    create(:point, user: user, timestamp: 1)

    described_class.perform_now(user.id, notify: true)

    expect(Achievements::Progress.current_exploration.where(user: user)).to be_present
  ensure
    Flipper.remove(:achievements)
  end

  describe '.schedule' do
    it 'collapses a burst of changes into one delayed check' do
      expect { 5.times { |i| described_class.schedule(user.id, oldest_timestamp: 100 + i) } }
        .to have_enqueued_job(described_class).with(user.id).exactly(:once)
    end

    it 'hands the oldest scheduled timestamp to the check' do
      with_current_progress
      [300, 100, 200].each { |timestamp| described_class.schedule(user.id, oldest_timestamp: timestamp) }
      checker = instance_double(Achievements::RegionSetChecker, call: nil)
      allow(Achievements::RegionSetChecker).to receive(:new)
        .with(user, notify: true, oldest_timestamp: 100).and_return(checker)

      described_class.perform_now(user.id)

      expect(checker).to have_received(:call)
    end

    it 'clears the handled timestamps once the check succeeds' do
      described_class.schedule(user.id, oldest_timestamp: 100)
      described_class.perform_now(user.id)

      expect(described_class.pending_timestamps(user.id)).to be_empty
    end

    it 'keeps a change with the same timestamp that arrives during the check' do
      described_class.schedule(user.id, oldest_timestamp: 100)
      checker = instance_double(Achievements::RegionSetChecker)
      allow(checker).to receive(:call) { described_class.schedule(user.id, oldest_timestamp: 100) }
      allow(Achievements::RegionSetChecker).to receive(:new).and_return(checker)

      described_class.perform_now(user.id)

      expect(described_class.pending_timestamps(user.id)).to eq([100])
    end

    it 'schedules again once the pending check has started' do
      described_class.schedule(user.id, oldest_timestamp: 100)
      described_class.perform_now(user.id)

      expect { described_class.schedule(user.id, oldest_timestamp: 200) }
        .to have_enqueued_job(described_class).with(user.id)
    end

    it 'keeps the pending timestamp when the check fails' do
      described_class.schedule(user.id, oldest_timestamp: 100)
      allow(Achievements::RegionSetChecker).to receive(:new).and_raise(StandardError, 'boom')

      expect { described_class.perform_now(user.id) }.to raise_error(StandardError, 'boom')
      expect(described_class.pending_timestamps(user.id)).to eq([100])
    end

    it 'keeps the pending timestamp when the worker shuts down mid-check' do
      described_class.schedule(user.id, oldest_timestamp: 100)
      allow(Achievements::RegionSetChecker).to receive(:new).and_raise(Sidekiq::Shutdown)

      expect { described_class.perform_now(user.id) }.to raise_error(Sidekiq::Shutdown)
      expect(described_class.pending_timestamps(user.id)).to eq([100])
    end

    it 'releases the debounce window after a check' do
      described_class.schedule(user.id)
      described_class.perform_now(user.id)

      expect { described_class.schedule(user.id) }.to have_enqueued_job(described_class).with(user.id)
    end
  end

  describe '.defer' do
    it 'hands the change to the next check without scheduling one' do
      expect { described_class.defer(user.id, oldest_timestamp: 100) }.not_to have_enqueued_job(described_class)
      expect(described_class.pending_timestamps(user.id)).to eq([100])
    end
  end
end
