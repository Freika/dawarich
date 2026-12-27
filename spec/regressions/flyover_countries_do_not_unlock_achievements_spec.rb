# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Achievements after a flight' do
  before { create(:region) }

  # Both countries, the flight region and the entire trace are synthetic, in the open South Pacific.
  let(:user) { create(:user, settings: { 'min_minutes_spent_in_city' => 60 }) }
  let(:base_timestamp) { Time.utc(2026, 1, 1).to_i }
  let!(:visited) do
    create(:country, name: 'Anchorwater', iso_a2: 'XH', iso_a3: 'XHM',
                     geom: 'MULTIPOLYGON (((-151 -51, -149 -51, -149 -49, -151 -49, -151 -51)))')
  end
  let!(:flown_over) do
    create(:country, name: 'Skywater', iso_a2: 'XF', iso_a3: 'XFL',
                     geom: 'MULTIPOLYGON (((-141 -51, -127 -51, -127 -49, -141 -49, -141 -51)))')
  end

  # An hour on the ground, then an hour in the air.
  def record_trip(flight_velocity: 250)
    7.times do |index|
      create(:point, user:, country: visited, longitude: -150, latitude: -50,
                     timestamp: base_timestamp + index * 600, velocity: 0, anomaly: false)
      create(:point, user:, country: flown_over, longitude: -140 + index * 2, latitude: -50,
                     timestamp: base_timestamp + 4200 + index * 600, velocity: flight_velocity, anomaly: false)
    end
  end

  def check
    Achievements::RegionSetChecker.new(user, notify: false).call
    Achievements::Progress.find_by!(user:, achievement_key: 'exploration')
  end

  it 'unlocks a country visited on the ground but not a country flown over for an hour' do
    record_trip

    expect(check.state.fetch('earned').keys).to contain_exactly('XH')
  end

  it 'does not unlock a region flown over for an hour' do
    Region.create!(code: 'XF-SKY',
                   geom: 'MULTIPOLYGON (((-141 -51, -127 -51, -127 -49, -141 -49, -141 -51)))')
    record_trip

    expect(check.state.fetch('dwell').keys).not_to include('XF-SKY')
  end

  it 'still counts slow travel through a country' do
    record_trip(flight_velocity: 60)

    expect(check.state.fetch('earned').keys).to contain_exactly('XH', 'XF')
  end

  it 'finishes the check when a stored speed is beyond what the database can hold' do
    record_trip
    user.points.order(:timestamp).first.update_column(:velocity, '1e309')

    expect(check.state.fetch('earned').keys).to contain_exactly('XH')
  end

  it 'drops flight time counted before and keeps countries already unlocked' do
    record_trip
    Achievements::Progress.create!(
      user:, achievement_key: 'exploration',
      state: { 'cursor' => base_timestamp + 7800, 'dwell' => { 'XF' => 3000, 'XZ' => 3600 },
               'threshold_seconds' => 3600,
               'earned' => { 'XZ' => '2025-01-01T00:00:00Z' }, 'calculation_version' => 7,
               'inserted_through' => user.points.maximum(:created_at).utc.iso8601(6) }
    )

    state = check.state

    expect(state.fetch('earned').keys).to contain_exactly('XH', 'XZ')
    expect(state.fetch('dwell')).not_to have_key('XF')
  end
end
