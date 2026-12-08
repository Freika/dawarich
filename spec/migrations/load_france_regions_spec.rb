# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261129120000_load_france_regions.rb')

RSpec.describe LoadFranceRegions do
  subject(:migration) { described_class.new }

  it 'loads the French regions' do
    create(:country)

    migration.up

    expect(Region.where(code: %w[FR-IDF FR-BRE FR-974]).count).to eq(3)
  end

  it 'skips loading on a fresh install without countries' do
    expect { migration.up }.not_to change(Region, :count)
  end

  it 'keeps one row per French region when it runs again' do
    create(:country)
    migration.up

    expect { migration.up }.not_to change(Region, :count)
    expect(Region.where(code: 'FR-IDF').count).to eq(1)
  end

  it 'keeps the regions and queues the rebuild on a rerun after the job queue was unreachable' do
    create(:country)
    allow(Achievements::BulkCheckJob).to receive(:perform_later).and_raise(RedisClient::CannotConnectError)
    migration.up
    expect(Region.where(code: 'FR-IDF')).to exist

    allow(Achievements::BulkCheckJob).to receive(:perform_later).and_call_original

    expect { migration.up }.to have_enqueued_job(Achievements::BulkCheckJob)
  end

  it 'queues the rebuild on a rerun after the job was not enqueued' do
    allow(Achievements::BulkCheckJob).to receive(:perform_later).and_return(false)
    migration.up

    allow(Achievements::BulkCheckJob).to receive(:perform_later).and_call_original

    expect { migration.up }.to have_enqueued_job(Achievements::BulkCheckJob)
  end

  it 'leaves France awards to the rebuild, which takes back single-card ones' do
    award = create(:user_achievement, achievement_key: 'country_fr')

    migration.up

    expect(UserAchievement.exists?(award.id)).to be(true)
  end

  it 'queues the rebuild only once when it runs again' do
    migration.up

    expect { migration.up }.not_to have_enqueued_job(Achievements::BulkCheckJob)
  end

  it 'rebuilds every user silently and takes back single-card France awards' do
    expect { migration.up }.to have_enqueued_job(Achievements::BulkCheckJob)
      .with(notify: false, rebuild: true, revoke: ['country_fr'])
  end
end
