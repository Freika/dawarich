# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261219190000_load_trinidad_tobago_and_qatar_regions.rb')

RSpec.describe LoadTrinidadTobagoAndQatarRegions do
  subject(:migration) { described_class.new }

  def regions_at(lon, lat)
    Region.where('ST_Covers(geom, ST_SetSRID(ST_Point(?, ?), 4326))', lon, lat).pluck(:code)
  end

  it 'leaves fresh installs to the seeds' do
    expect { migration.up }.not_to change(Region, :count)
    expect(Achievements::BulkCheckJob).not_to have_been_enqueued
  end

  it 'repairs a partial catalog and queues only one silent rebuild on replay' do
    create(:country)
    create(:region, code: 'QA-RA', geom: 'MULTIPOLYGON (((50 24, 52 24, 52 26, 50 26, 50 24)))')
    create(:region, code: 'TT-TOB')

    2.times { migration.up }

    expect(regions_at(51.20, 25.37)).to eq(['QA-SH'])
    expect(regions_at(51.40, 25.28)).to eq(['QA-RA'])
    expect(regions_at(51.53, 25.28)).to eq(['QA-DA'])
    expect(regions_at(-60.736, 11.18)).to eq(['TT-TOB'])
    expect(regions_at(-60.55, 11.30)).to eq(['TT-TOB'])
    expect(regions_at(-61.173, 10.305)).to eq(['TT-MRC'])
    expect(Achievements::BulkCheckJob).to have_been_enqueued.with(notify: false, rebuild: true).once
  end

  it 'rebuilds historical dwell without revoking awards or sending notifications' do
    user = create(:user)
    create(:country)
    award = create(:user_achievement, user:, achievement_key: 'country_qa')
    start = Time.utc(2025, 6, 1).to_i
    [[51.20, 25.37], [-60.71, 11.22], [-61.10, 10.32]].each_with_index do |(lon, lat), index|
      8.times do |step|
        create(:point, user:, longitude: lon, latitude: lat, timestamp: start + index.days.to_i + step * 600)
      end
    end
    state = {
      'cursor' => user.points.maximum(:timestamp),
      'inserted_through' => user.points.maximum(:created_at).utc.iso8601(6),
      'threshold_seconds' => 1.hour.to_i,
      'calculation_version' => Achievements::RegionSetChecker::CALCULATION_VERSION,
      'dwell' => { 'QA-RA' => 4200 }
    }
    progress = create(:achievement_progress, user:, achievement_key: 'exploration', state:)

    perform_enqueued_jobs { migration.up }

    expect(progress.reload.state['earned'].keys).to include('QA-SH', 'TT-TOB', 'TT-MRC')
    expect(progress.state['dwell']).not_to have_key('QA-RA')
    expect(award.reload.achievement_key).to eq('country_qa')
    expect(user.notifications).to be_empty
    expect(user.achievement_unlock_events).to be_empty
  end

  it 'keeps the regions and retries the rebuild after a queue failure' do
    create(:country)
    allow(Achievements::BulkCheckJob).to receive(:perform_later).and_raise(RedisClient::CannotConnectError)
    migration.up
    expect(regions_at(51.20, 25.37)).to eq(['QA-SH'])

    allow(Achievements::BulkCheckJob).to receive(:perform_later).and_call_original
    expect { migration.up }.to have_enqueued_job(Achievements::BulkCheckJob)
  end
end
