# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Trips::Detection::Runner do
  subject(:run) { described_class.new(user).call }

  let(:user) { create(:user, settings: { 'timezone' => 'Europe/Berlin', 'locale' => 'en' }) }
  let(:place) { create(:place, user:, latitude: 52.52, longitude: 13.405) }

  def point_at(lon, lat, time)
    create(:point, user:, lonlat: "POINT(#{lon} #{lat})", timestamp: time.to_i)
  end

  def at_home(time) = point_at(13.405, 52.52, time)
  def in_lisbon(time) = point_at(-9.1393, 38.7223, time)

  before do
    create(:home, user:, place:)
    at_home(Time.utc(2026, 1, 1, 12)) # the user has been recorded at home
  end

  context 'with a same-day return from about 40 km away' do
    let(:departure) { Time.utc(2026, 6, 1, 7) }

    before do
      at_home(departure)
      point_at(14.0, 52.52, departure + 1.hour)
      point_at(14.0, 52.52, departure + 5.hours)
      at_home(departure + 6.hours)
    end

    def configure_day_trips(**options)
      rules = { 'enabled' => true }.merge(options.stringify_keys)
      user.update!(settings: user.settings.merge('day_trips' => rules))
    end

    it 'keeps the existing behavior by default' do
      expect(run).to be_empty
    end

    it 'reconciles idempotently and drops untouched outings when disabled' do
      configure_day_trips
      expect(run.sole).to have_attributes(started_at: departure, ended_at: departure + 6.hours)
      expect(described_class.new(user).call).to be_empty
      configure_day_trips(enabled: false)
      expect { described_class.new(user).call }.to change(user.trips, :count).by(-1)
    end

    it 'respects a higher distance threshold' do
      configure_day_trips(distance_km: 50)
      expect(run).to be_empty
    end

    it 'does not apply the day distance to overnight stays' do
      configure_day_trips
      point_at(14.0, 52.52, departure + 1.day)
      point_at(14.0, 52.52, departure + 2.days)
      at_home(departure + 2.days + 1.hour)
      expect(run.sole.started_at).to eq(departure)
    end

    it 'excludes Work visits by default and allows explicitly clearing the exclusion' do
      configure_day_trips
      office = create(:place, user:, longitude: 14.0, latitude: 52.52)
      office.tags << Tag.work_tag!(user)
      create(:visit, user:, place: office, started_at: departure + 1.hour, ended_at: departure + 5.hours)
      expect(run).to be_empty
      configure_day_trips(excluded_tag_ids: [])
      expect(described_class.new(user).call.size).to eq(1)
    end

    it 'ignores declined visits and visits outside the outing for a custom exclusion' do
      tag = create(:tag, user:)
      configure_day_trips(excluded_tag_ids: [tag.id])
      stop = create(:place, user:, longitude: 14.0, latitude: 52.52)
      stop.tags << tag
      create(:visit, user:, place: stop, started_at: departure - 2.hours, ended_at: departure - 1.hour)
      create(:visit, user:, place: stop, status: :declined, started_at: departure, ended_at: departure + 1.hour)
      expect(run.size).to eq(1)
      create(:visit, user:, place: stop, started_at: departure + 1.hour, ended_at: departure + 3.hours)
      expect { described_class.new(user).call }.to change(user.trips, :count).by(-1)
    end

    it 'keeps user-edited outings when the feature is switched off' do
      configure_day_trips
      trip = run.sole
      trip.update!(user_edited_at: Time.current)
      configure_day_trips(enabled: false)
      expect { described_class.new(user).call }.not_to change(user.trips, :count)
    end

    it 'does not overwrite a manual trip covering the same period' do
      configure_day_trips
      create(:trip, user:, origin: :manual, started_at: departure + 1.hour, ended_at: departure + 4.hours)
      expect { run }.not_to change(user.trips, :count)
    end

    it 'discards a scan when the day trip rules have changed' do
      configure_day_trips
      User.find(user.id).update!(settings: user.settings.merge('day_trips' => { 'enabled' => false }))
      expect { run }.not_to change(user.trips, :count)
    end
  end

  context 'with a closed stay in Lisbon' do
    before do
      at_home(Time.utc(2026, 10, 10, 6))
      in_lisbon(Time.utc(2026, 10, 10, 14))
      in_lisbon(Time.utc(2026, 10, 14, 9))
      at_home(Time.utc(2026, 10, 14, 18))
    end

    it 'creates the trip for a closed stay in Lisbon' do
      expect { run }.to change(user.trips.origin_detected, :count).by(1)
      expect(described_class.new(user).call).to be_empty # the second run finds it in place
      expect(user.trips.sole).to have_attributes(started_at: Time.utc(2026, 10, 10, 6),
                                                 ended_at: Time.utc(2026, 10, 14, 18))
    end

    it 'removes untouched Detected Trips when the last Home is gone' do
      run
      user.homes.destroy_all
      expect { described_class.new(user).call }.to change(user.trips, :count).by(-1)
    end

    it 'names trips in the language of the user' do
      user.update!(settings: user.settings.merge('locale' => 'de'))
      expect(run.sole.name).to start_with('Reise, ')
    end
  end

  # Duplicate data: a point at home and a far point recorded in the same second.
  it 'creates the trip when a point at home shares its timestamp with a far point' do
    at_home(Time.utc(2026, 10, 10, 14))
    in_lisbon(Time.utc(2026, 10, 10, 14))
    in_lisbon(Time.utc(2026, 10, 14, 9))
    at_home(Time.utc(2026, 10, 14, 18))

    expect(run.sole).to have_attributes(started_at: Time.utc(2026, 10, 10, 14), ended_at: Time.utc(2026, 10, 14, 18))
  end

  it 'does nothing for a user without a Home' do
    expect(described_class.new(create(:user)).call).to be_empty
  end

  it 'recognizes a previously skipped stay after this user increases the limit' do
    in_lisbon(Time.utc(2026, 3, 1, 12))
    in_lisbon(Time.utc(2026, 6, 29, 12))
    at_home(Time.utc(2026, 6, 30, 12))

    expect(run).to be_empty
    user.reload.update!(settings: user.settings.merge('trip_detection_max_days' => 120))
    expect(described_class.new(user).call.size).to eq(1)
    expect(user.reload.safe_settings.trip_detection_long_absence?).to be(false)
  end

  it 'discards a scan if the limit was lowered before reconciliation' do
    user.update!(settings: user.settings.merge('trip_detection_max_days' => 180))
    in_lisbon(Time.utc(2026, 3, 1, 12))
    in_lisbon(Time.utc(2026, 6, 29, 12))
    at_home(Time.utc(2026, 6, 30, 12))
    User.find(user.id).update!(settings: user.settings.merge('trip_detection_max_days' => 90))

    expect { run }.not_to change(user.trips, :count)
    expect(run).to be_empty
  end

  it 'does not restore a stale hint after a concurrent limit change' do
    in_lisbon(Time.utc(2026, 3, 1, 12))
    in_lisbon(Time.utc(2026, 6, 29, 12))
    at_home(Time.utc(2026, 6, 30, 12))
    User.find(user.id).update!(settings: user.settings.merge('trip_detection_max_days' => 180))

    expect(run).to be_empty
    expect(user.reload.safe_settings.trip_detection_long_absence?).to be(false)
    expect(user.safe_settings.trip_detection_max_days).to eq(180)
  end

  it 'records a skipped long absence and clears it again' do
    in_lisbon(Time.utc(2026, 3, 1, 12))
    in_lisbon(Time.utc(2026, 6, 29, 12))
    at_home(Time.utc(2026, 6, 30, 12))

    expect(run).to be_empty
    expect(user.reload.safe_settings.trip_detection_long_absence?).to be(true)

    user.points.where(timestamp: Time.utc(2026, 2, 1).to_i..Time.utc(2026, 6, 29, 12).to_i).delete_all
    described_class.new(user).call
    expect(user.reload.safe_settings.trip_detection_long_absence?).to be(false)
  end

  it 'creates the phone trip inside a long run of sparse photos and still records the long absence' do
    photos = { user:, lonlat: 'POINT(-9.1393 38.7223)', tracker_id: 'photos' }
    create(:point, **photos, timestamp: Time.utc(2026, 2, 1, 12).to_i)
    create(:point, **photos, timestamp: Time.utc(2026, 7, 1, 12).to_i)
    create(:point, **photos, lonlat: 'POINT(13.405 52.52)', timestamp: Time.utc(2026, 7, 2, 12).to_i)
    at_home(Time.utc(2026, 4, 10, 6))
    in_lisbon(Time.utc(2026, 4, 10, 14))
    in_lisbon(Time.utc(2026, 4, 14, 9))
    at_home(Time.utc(2026, 4, 14, 18))

    expect(run.sole).to have_attributes(started_at: Time.utc(2026, 4, 10, 6), ended_at: Time.utc(2026, 4, 14, 18))
    expect(user.reload.safe_settings.trip_detection_long_absence?).to be(true)
  end

  it 'leaves the user row alone when the long-absence flag does not change' do
    in_lisbon(Time.utc(2026, 3, 1, 12))
    in_lisbon(Time.utc(2026, 6, 29, 12))
    at_home(Time.utc(2026, 6, 30, 12))
    run
    user.update_columns(updated_at: 1.day.ago)
    written_at = user.reload.updated_at

    described_class.new(user).call
    expect(user.reload.updated_at).to eq(written_at)
  end

  it 'writes nothing for a user who never had a long absence' do
    user.update_columns(updated_at: 1.day.ago)
    written_at = user.reload.updated_at
    run
    expect(user.reload.updated_at).to eq(written_at)
    expect(user.settings).not_to have_key('trip_detection_long_absence')
  end

  it 'keeps the other settings when it writes the long-absence flag' do
    in_lisbon(Time.utc(2026, 3, 1, 12))
    in_lisbon(Time.utc(2026, 6, 29, 12))
    at_home(Time.utc(2026, 6, 30, 12))

    run
    expect(user.reload.settings).to include('timezone' => 'Europe/Berlin', 'locale' => 'en',
                                            'trip_detection_long_absence' => true)
  end
end
