# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RegularRoutes::YearRoutes, :regular_routes do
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
end
