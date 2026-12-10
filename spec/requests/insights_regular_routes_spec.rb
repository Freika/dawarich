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

  def slides
    card.css('[data-testid="regular-route-slide"]')
  end

  it 'shows a route with how often, when and which way it is taken' do
    commute_week(from: home, to: office)

    slide = slides.first

    expect(slide.text.squish).to include('Flat', 'Office', '10 trips', 'Weekdays', 'there around 08:00',
                                         'back around 17:00', 'Always the same way')
    expect(slide.at_css('a')['href']).to eq('/map?date=2026-01-09')
  end

  it 'draws the usual way and marks both ends on a map of its own' do
    commute_week(from: home, to: office)
    regular_trip(user, home, office, departed_at: Time.zone.local(2026, 1, 12, 8),
                                     waypoints: [[13.40, 52.50], [13.42, 52.53], [13.44, 52.50]])

    map = slides.first.at_css('[data-controller="regular-route-map"]')
    usual = JSON.parse(map['data-regular-route-map-usual-value'])
    others = JSON.parse(map['data-regular-route-map-others-value'])

    expect(usual.map(&:first).minmax).to eq([13.40, 13.44])
    expect(usual.map(&:last).max).to eq(52.50)
    expect(others.size).to eq(1)
    expect(others.first.map(&:last).max).to be > 52.52
    expect(JSON.parse(map['data-regular-route-map-ends-value'])).to eq([[13.40, 52.50], [13.44, 52.50]])
  end

  it 'draws the route in the track color the user picked for the map' do
    user.update!(settings: user.settings.merge('track_color' => '#E11D48'))
    commute_week(from: home, to: office)

    slide = slides.first

    expect(slide.at_css('[data-controller="regular-route-map"]')['data-regular-route-map-track-color-value'])
      .to eq('#E11D48')
    expect(slide.css('[data-testid="route-legend"]').map { it['style'] }).to all(include('#E11D48'))
  end

  it 'puts each route on its own slide with a dot to jump to it' do
    commute_week(from: home, to: office)
    gym = create(:place, user:, name: 'Gym', latitude: 52.52, longitude: 13.40, lonlat: 'POINT(13.40 52.52)')
    5.times do |day|
      regular_trip(user, home, gym, departed_at: Time.zone.local(2026, 2, 2 + day, 19),
                                    waypoints: [[13.40, 52.50], [13.40, 52.52]])
    end

    expect(slides.size).to eq(2)
    expect(card.css('[data-regular-routes-carousel-target="dot"]').map { it['data-index'] }).to eq(%w[0 1])
  end

  it 'starts a route at home even when most trips start elsewhere' do
    create(:home, user:, place: home)
    commute_week(from: office, to: home)
    regular_trip(user, office, home, departed_at: Time.zone.local(2026, 1, 12, 9), waypoints: straight)

    text = slides.first.text.squish

    expect(text.index('Flat')).to be < text.index('Office')
    expect(text).to include('there around 17:00', 'back around 08:00')
    map = slides.first.at_css('[data-controller="regular-route-map"]')
    expect(JSON.parse(map['data-regular-route-map-ends-value']).first).to eq([13.40, 52.50])
  end

  it 'leaves out a route whose place was deleted after the routes were cached' do
    commute_week(from: home, to: office)
    expect(slides.size).to eq(1)

    Visit.where(place: office).update_all(place_id: nil)
    office.delete

    expect(slides).to be_empty
  end

  it 'leaves out a route whose place was moved into a privacy zone after the routes were cached' do
    clinic = create(:place, user:, name: 'Clinic', latitude: 52.60, longitude: 13.60, lonlat: 'POINT(13.60 52.60)')
    create(:tag, :privacy_zone, user:, places: [clinic])
    commute_week(from: home, to: office)
    expect(slides.size).to eq(1)

    office.update!(latitude: 52.60, longitude: 13.60, lonlat: 'POINT(13.60 52.60)')

    expect(card.text).not_to include('Office')
    expect(card.to_html).not_to include('13.6')
  end

  it 'shows the rest of the details when route detection fails in the database' do
    allow(RegularRoutes::Detector).to receive(:new).and_raise(ActiveRecord::StatementInvalid, 'GEOSIntersects')

    expect(card.text.squish).to include('No trip repeated 5 times yet this year.')
    expect(response).to have_http_status(:ok)
  end

  it 'shows the routes an hour after a failed detection, with page caching on' do
    commute_week(from: home, to: office)
    allow(RegularRoutes::Detector).to receive(:new).and_raise(ActiveRecord::StatementInvalid, 'GEOSIntersects')
    ActionController::Base.perform_caching = true
    expect(slides).to be_empty

    allow(RegularRoutes::Detector).to receive(:new).and_call_original
    expect(slides).to be_empty

    travel 61.minutes
    expect(slides.size).to eq(1)
  ensure
    ActionController::Base.perform_caching = false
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
