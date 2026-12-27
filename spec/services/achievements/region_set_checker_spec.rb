# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Achievements::RegionSetChecker do
  let(:user) { create(:user) }
  let(:base_ts) { DateTime.new(2026, 1, 1).to_i }
  let(:bavaria) { 'MULTIPOLYGON (((11.0 48.0, 11.0 49.0, 12.0 49.0, 12.0 48.0, 11.0 48.0)))' }

  def exploration
    Achievements::Progress.find_by(user: user, achievement_key: 'exploration')
  end

  def create_dwell_points(count: 8, lon: 11.5, lat: 48.5, step: 600, start_at: base_ts)
    count.times do |i|
      create(:point, user:, longitude: lon, latitude: lat, timestamp: start_at + (i * step))
    end
  end

  def seed_germany(with_country_id: true)
    create(:region, code: 'DE-BY', geom: bavaria)
    germany = create(:country, name: 'Germany', iso_a2: 'DE', iso_a3: 'DEU', geom: bavaria)
    create_dwell_points
    user.points.update_all(country_id: germany.id) if with_country_id
  end

  it 'counts existing points when boundaries are seeded after the first check' do
    create_dwell_points
    described_class.new(user, notify: false).call
    expect(Achievements::Progress.current_exploration.where(user: user)).to be_empty

    create(:country, name: 'Germany', iso_a2: 'DE', iso_a3: 'DEU', geom: bavaria)
    create(:region, code: 'DE-BY', geom: bavaria)
    described_class.new(user, notify: false).call

    expect(exploration.state['earned'].keys).to include('DE', 'DE-BY')
  end

  it 'waits for the regions loaded after countries during seeding' do
    create_dwell_points
    create(:country, name: 'Germany', iso_a2: 'DE', iso_a3: 'DEU', geom: bavaria)
    described_class.new(user, notify: false).call
    expect(Achievements::Progress.current_exploration.where(user:)).to be_empty

    create(:region, code: 'DE-BY', geom: bavaria)
    described_class.new(user, notify: false).call
    expect(exploration.state['earned'].keys).to include('DE', 'DE-BY')
  end

  it 'keeps earlier progress stale until a full recalculation can use both catalogs' do
    state = { 'cursor' => base_ts, 'calculation_version' => 5, 'dwell' => {}, 'earned' => {} }
    create(:achievement_progress, user:, achievement_key: 'exploration', state:)
    create_dwell_points
    described_class.new(user, notify: false).call
    expect(exploration.state).to eq(state)

    create(:region, code: 'DE-BY', geom: bavaria)
    described_class.new(user, notify: false).call
    expect(exploration.state).to eq(state)

    create(:country, name: 'Germany', iso_a2: 'DE', iso_a3: 'DEU', geom: bavaria)
    described_class.new(user, notify: false).call
    expect(exploration.state['earned'].keys).to include('DE', 'DE-BY')
  end

  it 'does not advance a migrated progress row before boundaries are seeded' do
    state = { 'earned' => { 'DE' => Time.at(base_ts).utc.iso8601 }, 'cursor' => 0, 'dwell' => {} }
    create(:achievement_progress, user:, achievement_key: 'exploration', state:)
    create_dwell_points

    described_class.new(user, notify: false).call

    expect(exploration.state).to eq(state)
  end

  describe 'the two mechanisms' do
    before { seed_germany }

    it 'credits the subdivision and the country from one pass' do
      described_class.new(user, notify: false).call

      expect(exploration.state['earned'].keys).to include('DE-BY', 'DE')
    end

    it 'keeps a single shared cursor' do
      described_class.new(user, notify: false).call

      expect(exploration.state['cursor']).to eq(base_ts + (7 * 600))
      expect(exploration.state['inserted_through']).to eq(user.points.maximum(:created_at).utc.iso8601(6))
      expect(exploration.state['calculation_version']).to eq(described_class::CALCULATION_VERSION)
      expect(exploration.state['threshold_seconds']).to eq(60.minutes.to_i)
    end

    it 'withholds the country award until every subdivision is earned' do
      described_class.new(user, notify: false).call

      expect(user.user_achievements.pluck(:achievement_key)).not_to include('country_de')
    end

    it 'never revokes an earned code' do
      described_class.new(user, notify: false).call
      user.points.delete_all
      create_dwell_points(count: 2, lon: 0.5, lat: 0.5)
      described_class.new(user, notify: false).call

      expect(exploration.state['earned']).to have_key('DE-BY')
    end

    it 'does not accumulate dwell twice when re-run against an unchanged cursor' do
      described_class.new(user, notify: false).call
      dwell = exploration.state['dwell'].dup

      described_class.new(user, notify: false).call

      expect(exploration.state['dwell']).to eq(dwell)
    end
  end

  describe 'unlock date' do
    include ActiveSupport::Testing::TimeHelpers

    before { seed_germany }

    it 'records when the region was actually visited, not when the check ran' do
      travel_to(Time.at(base_ts).utc + 5_000_000) do
        described_class.new(user, notify: false).call
      end

      expect(Time.iso8601(exploration.state['earned']['DE-BY']).to_i).to eq(base_ts)
      expect(Time.iso8601(exploration.state['earned']['DE']).to_i).to eq(base_ts)
    end

    it 'still records the true visit date on a backfill running long after the fact' do
      travel_to(Time.at(base_ts).utc + 5_000_000) do
        described_class.new(user, notify: false, oldest_timestamp: base_ts - 1).call
      end

      expect(Time.iso8601(exploration.state['earned']['DE-BY']).to_i).to eq(base_ts)
    end
  end

  describe 'flat countries' do
    let(:luxembourg_geom) { 'MULTIPOLYGON (((5.8 49.4, 5.8 50.2, 6.5 50.2, 6.5 49.4, 5.8 49.4)))' }

    before do
      create(:region)
      luxembourg = create(:country, name: 'Luxembourg', iso_a2: 'LU', iso_a3: 'LUX', geom: luxembourg_geom)
      create_dwell_points(lon: 6.1, lat: 49.6)
      user.points.update_all(country_id: luxembourg.id)
    end

    it 'awards a flat country as soon as it is visited' do
      described_class.new(user, notify: true).call

      expect(user.user_achievements.pluck(:achievement_key)).to include('country_lu')
      expect(user.achievement_unlock_events.pending.pluck(:kind, :key)).to include(%w[geography LU])
      expect(user.achievement_unlock_events.where(kind: 'set', key: 'country_lu')).to be_empty
    end

    it 'awards silently without queueing reveal cards' do
      described_class.new(user, notify: false).call

      expect(user.user_achievements.pluck(:achievement_key)).to include('country_lu')
      expect(user.achievement_unlock_events).to be_empty
    end

    it 'describes flat-country completion as a country, not a region' do
      described_class.new(user, notify: true).call

      expect(user.notifications.pluck(:content)).to include('You explored this country.')
    end
  end

  describe 'completed collection reveals' do
    it 'awards and announces a thematic set once using country visits alone' do
      earned = %w[EE LV LT].index_with { '2026-05-01T10:00:00Z' }
      create(:achievement_progress, user: user, achievement_key: 'exploration', state: { 'earned' => earned })

      2.times { described_class.new(user, notify: true).call }

      expect(user.user_achievements.where(achievement_key: 'thematic_baltics_v1').count).to eq(1)
      expect(user.achievement_unlock_events.where(kind: 'set', key: 'thematic_baltics_v1').count).to eq(1)
      expect(user.notifications.where(title: 'Baltics completed!').count).to eq(1)
      expect(user.notifications.find_by!(title: 'Baltics completed!').action_path).to eq('/achievements')
    end

    it 'backfills thematic awards without announcements or reveal events' do
      earned = %w[EE LV LT].index_with { '2026-05-01T10:00:00Z' }
      create(:achievement_progress, user: user, achievement_key: 'exploration', state: { 'earned' => earned })

      described_class.new(user, notify: false).call

      expect(user.user_achievements.where(achievement_key: 'thematic_baltics_v1')).to exist
      expect(user.achievement_unlock_events).to be_empty
      expect(user.notifications).to be_empty
    end

    it 'queues the completed country card only once' do
      earned = Achievements::Registry.find('country_de').region_codes.index_with { Time.current.iso8601 }
      create(:achievement_progress, user: user, achievement_key: 'exploration', state: { 'earned' => earned })

      described_class.new(user, notify: true).call
      described_class.new(user, notify: true).call

      expect(user.user_achievements.where(achievement_key: 'country_de').count).to eq(1)
      expect(user.achievement_unlock_events.pending.where(kind: 'set', key: 'country_de').count).to eq(1)
    end

    it 'queues no completed card on a silent run' do
      earned = Achievements::Registry.find('country_de').region_codes.index_with { Time.current.iso8601 }
      create(:achievement_progress, user: user, achievement_key: 'exploration', state: { 'earned' => earned })

      described_class.new(user, notify: false).call

      expect(user.user_achievements.where(achievement_key: 'country_de')).to exist
      expect(user.achievement_unlock_events).to be_empty
    end
  end

  describe 'country_id fallback' do
    before { seed_germany(with_country_id: false) }

    it 'still earns the country through the spatial path' do
      described_class.new(user, notify: false).call

      expect(exploration.state['earned']).to have_key('DE')
    end
  end

  describe 'notifications' do
    before { seed_germany }

    it 'announces a subdivision through its country set' do
      described_class.new(user, notify: true).call

      expect(user.notifications.pluck(:title)).to include('Bavaria explored!')
    end

    it 'announces a country through its continent set' do
      described_class.new(user, notify: true).call

      expect(user.notifications.pluck(:title)).to include('Germany explored!')
      expect(user.notifications.pluck(:content)).to include('Europe Explorer: 1/50 countries visited.')
    end

    it 'leads from every achievement notification to the achievements page' do
      described_class.new(user, notify: true).call

      expect(user.notifications.pluck(:action_path).uniq).to eq(['/achievements'])
    end

    it 'collapses a bulk earn into one digest instead of a notification flood' do
      stub_const("#{described_class}::REGION_NOTIFY_CAP", 1)

      described_class.new(user, notify: true).call

      titles = user.notifications.pluck(:title)
      expect(titles).to include('2 new areas explored!')
      expect(titles).not_to include('Bavaria explored!')
      expect(user.notifications.find_by!(title: '2 new areas explored!').action_path).to eq('/achievements')
    end

    it 'sends nothing when notifications are off' do
      described_class.new(user, notify: false).call

      expect(user.notifications).to be_empty
    end

    it 'is idempotent on re-run' do
      described_class.new(user, notify: true).call

      expect { described_class.new(user, notify: true).call }.not_to change(Notification, :count)
    end

    it 'writes notifications in the user locale' do
      user.persist_locale!(:de)

      described_class.new(user, notify: true).call

      expect(user.notifications.pluck(:title)).to include('Bavaria erkundet!')
    end
  end

  describe 'historical import recompute' do
    before { seed_germany }

    it 'replaces dwell rather than doubling it' do
      described_class.new(user, notify: false).call
      first = exploration.state['dwell']['DE-BY']

      described_class.new(user, notify: false, oldest_timestamp: base_ts - 1000).call

      expect(exploration.state['dwell']['DE-BY']).to eq(first)
    end

    it 'clears current dwell when every contributing point was deleted' do
      described_class.new(user, notify: false).call
      user.points.delete_all

      described_class.new(user, notify: false, oldest_timestamp: base_ts).call

      expect(exploration.reload.state['dwell']).to be_empty
      expect(exploration.state['earned']).to have_key('DE-BY')
    end

    it 'recomputes when the corrected point is exactly on the cursor boundary' do
      described_class.new(user, notify: false).call
      latest_point = user.points.order(:timestamp).last
      latest_point.destroy!

      described_class.new(user, notify: false, oldest_timestamp: latest_point.timestamp).call

      expect(exploration.reload.state['dwell']['DE-BY']).to eq(3_600)
    end
  end

  describe 'older rows becoming eligible' do
    it 'recaptures their global timestamp during a forced rebuild' do
      france_geom = 'MULTIPOLYGON (((2 48, 2 49, 3 49, 3 48, 2 48)))'
      france = create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA', geom: france_geom)
      future_points = 2.times.map do |index|
        create(:point, user: user, longitude: 2.5, latitude: 48.5, country_id: france.id,
                       timestamp: base_ts + 10_000 + (index * 600), anomaly: true)
      end
      seed_germany
      Point.where(id: future_points.map(&:id)).update_all(country_id: france.id)
      described_class.new(user, notify: false).call
      expect(exploration.state['cursor']).to eq(base_ts + 4_200)

      Point.where(id: future_points.map(&:id)).update_all(anomaly: false)
      described_class.new(user, notify: false, oldest_timestamp: base_ts).call

      expect(exploration.reload.state['cursor']).to eq(base_ts + 10_600)
      expect(exploration.state['dwell']['FR']).to eq(600)
    end
  end

  describe 'future-dated points' do
    before { seed_germany }

    it 'keeps later live points on the incremental path' do
      create(:point, user:, longitude: 11.5, latitude: 48.5, timestamp: 1.year.from_now.to_i)
      described_class.new(user, notify: false).call
      create(:point, user:, longitude: 11.5, latitude: 48.5, timestamp: Time.current.to_i)
      allow(Achievements::CountryDwellCalculator).to receive(:new).and_call_original

      described_class.new(user, notify: false).call

      expect(Achievements::CountryDwellCalculator).not_to have_received(:new).with(user, since: 0, through: anything)
    end
  end

  describe 'progress from calculation version 2' do
    before { seed_germany }

    it 'recomputes once and drops the id watermark' do
      legacy_state = { 'cursor' => base_ts + (7 * 600), 'point_id_cursor' => user.points.maximum(:id),
                       'dwell' => { 'DE-BY' => 4_200 }, 'earned' => {},
                       'threshold_seconds' => 60.minutes.to_i, 'calculation_version' => 2 }
      create(:achievement_progress, user:, achievement_key: 'exploration', state: legacy_state)

      described_class.new(user, notify: false).call

      expect(exploration.state).not_to have_key('point_id_cursor')
      expect(exploration.state['inserted_through']).to eq(user.points.maximum(:created_at).utc.iso8601(6))
      expect(exploration.state['calculation_version']).to eq(described_class::CALCULATION_VERSION)
      expect(exploration.state['dwell']['DE-BY']).to eq(4_200)
    end
  end

  describe 'insertion watermark' do
    before { seed_germany }

    it 'ignores rows committed after it read the watermark' do
      described_class.new(user, notify: false).call
      create(:point, user:, longitude: 11.5, latitude: 48.5, timestamp: base_ts + 5_000)
      checker = described_class.new(user, notify: false)
      racing = nil
      allow(checker).to receive(:inserted_after).and_wrap_original do |original, since|
        racing ||= create(:point, user:, longitude: 11.5, latitude: 48.5, timestamp: base_ts + 6_000)
        original.call(since)
      end

      checker.call

      expect(exploration.reload.state['cursor']).to eq(base_ts + 5_000)
    end
  end

  describe 'buffered device uploads' do
    before { seed_germany }

    it 'recomputes when newly inserted rows fall behind the timestamp cursor' do
      described_class.new(user, notify: false).call
      previous_inserted = Time.iso8601(exploration.state['inserted_through'])
      france_geom = 'MULTIPOLYGON (((2.0 48.0, 2.0 49.0, 3.0 49.0, 3.0 48.0, 2.0 48.0)))'
      france = create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA', geom: france_geom)
      create_dwell_points(lon: 2.5, lat: 48.5, start_at: base_ts - 10_000)
      user.points.where(country_id: nil).update_all(country_id: france.id)

      described_class.new(user, notify: false).call

      expect(exploration.reload.state['earned']).to have_key('FR')
      expect(Time.iso8601(exploration.state['inserted_through'])).to eq(user.points.maximum(:created_at))
      expect(Time.iso8601(exploration.state['inserted_through'])).to be > previous_inserted
    end

    it 'recaptures both bounds before retrying a stale full recomputation' do
      described_class.new(user, notify: false).call
      checker = described_class.new(user, notify: false, oldest_timestamp: base_ts - 1)
      original_commit = checker.method(:commit)
      attempts = 0

      allow(checker).to receive(:commit) do |deltas, **arguments|
        attempts += 1
        if attempts == 1
          france_geom = 'MULTIPOLYGON (((2.0 48.0, 2.0 49.0, 3.0 49.0, 3.0 48.0, 2.0 48.0)))'
          france = create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA', geom: france_geom)
          create_dwell_points(lon: 2.5, lat: 48.5, start_at: base_ts + 10_000)
          user.points.where(country_id: nil).update_all(country_id: france.id)
          described_class.new(user, notify: false).call
          false
        else
          original_commit.call(deltas, **arguments)
        end
      end

      checker.call

      expect(exploration.reload.state['dwell']['FR']).to eq(4_200)
      expect(exploration.state['cursor']).to eq(base_ts + 14_200)
      expect(attempts).to eq(2)
    end
  end

  describe 'when dwell stays below the threshold' do
    before do
      create(:region, code: 'DE-BY', geom: bavaria)
      create(:country)
      create_dwell_points(count: 2)
    end

    it 'accumulates dwell without earning' do
      described_class.new(user, notify: false).call

      expect(exploration.state['dwell']['DE-BY']).to eq(600)
      expect(exploration.state['earned']).to be_empty
    end

    it 're-evaluates stored dwell when the threshold changes without new points' do
      described_class.new(user, notify: false).call
      user.update!(settings: user.settings.merge('min_minutes_spent_in_city' => 10))

      described_class.new(user, notify: false).call

      expect(exploration.reload.state['earned']).to have_key('DE-BY')
      expect(exploration.state['threshold_seconds']).to eq(10.minutes.to_i)
    end

    it 'does not rewind the cursor when points were deleted before a threshold-only pass' do
      described_class.new(user, notify: false).call
      original_cursor = exploration.state['cursor']
      user.points.order(timestamp: :desc).first.destroy!
      user.update!(settings: user.settings.merge('min_minutes_spent_in_city' => 10))

      described_class.new(user, notify: false).call

      expect(exploration.reload.state['cursor']).to eq(original_cursor)
      expect(exploration.state['earned']).to have_key('DE-BY')
    end
  end

  describe 'when the user has no usable points' do
    it 'creates no progress row at all' do
      described_class.new(user, notify: false).call

      expect(exploration).to be_nil
    end

    it 'ignores points that carry no coordinates' do
      create(:point, user:, timestamp: base_ts).update_column(:lonlat, nil)

      described_class.new(user, notify: false).call

      expect(exploration).to be_nil
    end
  end
end
