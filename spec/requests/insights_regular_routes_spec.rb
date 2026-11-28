# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Regular routes on /insights', :regular_routes, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user, settings: { 'timezone' => 'Europe/Berlin' }) }
  let(:office) do
    create(:place, user:, name: 'Office', latitude: 52.50, longitude: 13.44, lonlat: 'POINT(13.44 52.50)')
  end
  let(:home) { create(:place, user:, name: 'Flat', latitude: 52.50, longitude: 13.40, lonlat: 'POINT(13.40 52.50)') }
  let(:straight) { [[13.40, 52.50], [13.44, 52.50]] }

  around { |example| travel_to(Time.utc(2026, 11, 28, 12)) { example.run } }

  before do
    sign_in user
    create(:stat, user:, year: 2026, month: 1, distance: 100_000, daily_distance: { '5' => 50_000 })
  end

  # Monday 5 to Friday 9 January 2026: out at 08:xx Berlin time, back at 17:xx.
  def commute_week(from:, to:)
    5.times do |day|
      morning = Time.find_zone('Europe/Berlin').local(2026, 1, 5 + day, 8)
      regular_trip(user, from, to, departed_at: morning, waypoints: straight)
      regular_trip(user, to, from, departed_at: morning + 9.hours, waypoints: straight.reverse)
    end
  end

  def card
    get details_insights_url(year: '2026')
    Nokogiri::HTML(response.body).at_css('[data-testid="regular-routes-card"]')
  end

  it 'lists a route with how often, when and which way it is taken' do
    commute_week(from: home, to: office)

    row = card.at_css('li')

    expect(row.text.squish).to include('Flat', 'Office', '10 trips', 'Weekdays', 'there around 08:00',
                                       'back around 17:00', 'Always the same way')
    expect(row.at_css('a')['href']).to eq('/map?date=2026-01-09')
  end

  it 'starts a route at home even when most trips start elsewhere' do
    create(:home, user:, place: home)
    commute_week(from: office, to: home)
    regular_trip(user, office, home, departed_at: Time.zone.local(2026, 1, 12, 9), waypoints: straight)

    text = card.at_css('li').text.squish

    expect(text.index('Flat')).to be < text.index('Office')
    expect(text).to include('there around 17:00', 'back around 08:00')
  end

  it 'says when no trip repeats yet' do
    expect(card.text.squish).to include('No trip repeated 5 times yet this year.')
  end

  it 'leaves the card out of the all-time view' do
    commute_week(from: home, to: office)

    get details_insights_url(year: 'all')

    expect(response.body).not_to include('regular-routes-card')
  end
end
