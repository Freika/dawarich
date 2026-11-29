# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RegularRoutes::YearRoutes, :regular_routes do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:home) { create(:place, user:, latitude: 52.50, longitude: 13.40, lonlat: 'POINT(13.40 52.50)') }
  let(:work) { create(:place, user:, latitude: 52.50, longitude: 13.44, lonlat: 'POINT(13.44 52.50)') }
  let(:straight) { [[13.40, 52.50], [13.44, 52.50]] }

  def trips(count, year:)
    count.times do |day|
      regular_trip(user, home, work, departed_at: Time.zone.local(year, 3, 2 + day, 8), waypoints: straight)
    end
  end

  def routes(year: 2026, masker: Maps::PrivacyZoneMasker.none)
    described_class.new(user, year:, privacy_zone_masker: masker).call
  end

  it 'finds the routes of the given calendar year only' do
    trips(5, year: 2025)

    expect(routes(year: 2025).size).to eq(1)
    expect(routes(year: 2024)).to be_empty
    expect(routes(year: 2026)).to be_empty
  end

  it 'serves the same routes for a day without detecting again' do
    routes

    trips(5, year: 2026)

    expect(routes).to be_empty
  end

  it 'detects again when the privacy zones change' do
    trips(5, year: 2026)
    routes
    zone = Maps::PrivacyZoneMasker::Circle.new(lon: 13.44, lat: 52.50, radius: 200)

    expect(routes(masker: Maps::PrivacyZoneMasker.new(user, circles: [zone]))).to be_empty
  end

  it 'detects again when the user moves to another time zone' do
    # 31 December in UTC, already 1 January in Tokyo.
    5.times do |trip|
      regular_trip(user, home, work, departed_at: Time.utc(2025, 12, 31, 15 + (trip * 2)), waypoints: straight)
    end
    expect(routes(year: 2026)).to be_empty

    user.update!(settings: user.settings.merge('timezone' => 'Asia/Tokyo'))

    expect(routes(year: 2026).size).to eq(1)
  end

  it 'gives up on a detection that runs past the time limit and shows no routes' do
    stub_const('RegularRoutes::YearRoutes::QUERY_TIMEOUT_MS', 50)
    allow_any_instance_of(RegularRoutes::Detector).to receive(:call) do
      ActiveRecord::Base.connection.select_value('SELECT pg_sleep(1)')
      [:finished_too_late]
    end

    expect(routes).to eq([])
  end

  it 'shows no routes for an hour after a failed detection, then detects again' do
    trips(5, year: 2026)
    allow_any_instance_of(RegularRoutes::Detector).to receive(:call)
      .and_raise(ActiveRecord::StatementInvalid, 'GEOS topology error')
    expect(routes).to be_empty

    allow_any_instance_of(RegularRoutes::Detector).to receive(:call).and_call_original
    expect(routes).to be_empty

    travel(61.minutes) { expect(routes.size).to eq(1) }
  end

  it 'does not read routes cached by an older version of the code' do
    trips(5, year: 2026)
    routes
    stub_const('RegularRoutes::YearRoutes::CACHE_VERSION', RegularRoutes::YearRoutes::CACHE_VERSION + 1)
    Visit.delete_all

    expect(routes).to be_empty
  end
end
