# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RegularRoutes::Detector, :regular_routes do
  let(:user) { create(:user) }
  let(:home) { create(:place, user:, latitude: 52.50, longitude: 13.40, lonlat: 'POINT(13.40 52.50)') }
  let(:work) { create(:place, user:, latitude: 52.50, longitude: 13.44, lonlat: 'POINT(13.44 52.50)') }
  let(:from) { Time.zone.parse('2026-03-01') }
  let(:to) { Time.zone.parse('2026-04-01') }
  let(:straight) { [[13.40, 52.50], [13.44, 52.50]] }
  let(:detour) { [[13.40, 52.50], [13.42, 52.52], [13.44, 52.50]] }

  def detect(masker: Maps::PrivacyZoneMasker.none, **options)
    described_class.new(user, from:, to:, privacy_zone_masker: masker, **options).call
  end

  def trip(origin, destination, day:, waypoints:, gap: 20.minutes)
    regular_trip(user, origin, destination, departed_at: from + day.days + 8.hours, waypoints:, gap:)
  end

  it 'finds one route with one variant for five trips along the same corridor' do
    5.times { |day| trip(home, work, day:, waypoints: straight) }

    routes = detect

    expect(routes.size).to eq(1)
    expect(routes.first.trip_count).to eq(5)
    expect(routes.first.variants.map { |variant| variant.trips.size }).to eq([5])
  end

  it 'leaves a trip along a different corridor out of the variant' do
    5.times { |day| trip(home, work, day:, waypoints: straight) }
    trip(home, work, day: 5, waypoints: detour)

    route = detect.first

    expect(route.trip_count).to eq(6)
    expect(route.variants.map { |variant| variant.trips.size }).to eq([5])
    expect(route.unmatched_count).to eq(1)
  end

  it 'merges both directions into one route and counts each direction' do
    3.times { |day| trip(home, work, day:, waypoints: straight) }
    2.times { |day| trip(work, home, day: day + 3, waypoints: straight.reverse) }

    route = detect.first

    expect(route.trip_count).to eq(5)
    expect([route.forward_count, route.backward_count]).to eq([3, 2])
    expect(route.origin_place_id).to eq(home.id)
    expect(route.variants.first.trips.size).to eq(5)
  end

  it 'treats places a few dozen meters apart as one end of the route' do
    next_door = create(:place, user:, latitude: 52.5005, longitude: 13.4005, lonlat: 'POINT(13.4005 52.5005)')
    3.times { |day| trip(home, work, day:, waypoints: straight) }
    2.times { |day| trip(next_door, work, day: day + 3, waypoints: [[13.4005, 52.5005], [13.44, 52.50]]) }
    create(:visit, user:, place: home, started_at: from + 10.days, ended_at: from + 10.days + 1.hour, duration: 3600)
    create(:visit, user:, place: next_door, started_at: from + 10.days + 1.hour + 2.minutes,
                   ended_at: from + 10.days + 3.hours, duration: 3600)

    routes = detect

    expect(routes.map(&:trip_count)).to eq([5])
    expect(routes.first.origin_place_id).to eq(home.id)
  end

  it 'ignores two stays too far apart in time to be one trip' do
    4.times { |day| trip(home, work, day:, waypoints: straight) }
    trip(home, work, day: 4, waypoints: straight, gap: 5.hours)

    expect(detect).to be_empty
  end

  it 'ignores trips shorter than 500 m' do
    corner = create(:place, user:, latitude: 52.50, longitude: 13.403, lonlat: 'POINT(13.403 52.50)')
    5.times { |day| trip(home, corner, day:, waypoints: [[13.40, 52.50], [13.403, 52.50]]) }

    expect(detect).to be_empty
  end

  it 'ignores trips outside the window' do
    5.times { |day| trip(home, work, day: day + 40, waypoints: straight) }

    expect(detect).to be_empty
  end

  it 'ignores a trip that departs before the window opens' do
    4.times { |day| trip(home, work, day: day + 1, waypoints: straight) }
    trip(home, work, day: -9.0 / 24, waypoints: straight) # departs one hour before `from`

    expect(detect).to be_empty
  end

  it 'hides a route that ends inside a privacy zone' do
    5.times { |day| trip(home, work, day:, waypoints: straight) }
    zone = Maps::PrivacyZoneMasker::Circle.new(lon: 13.44, lat: 52.50, radius: 200)

    expect(detect(masker: Maps::PrivacyZoneMasker.new(user, circles: [zone]))).to be_empty
  end

  it 'never anchors a visible place to a place inside a privacy zone' do
    entrance = create(:place, user:, latitude: 52.5009, longitude: 13.40, lonlat: 'POINT(13.40 52.5009)')
    8.times do |day|
      stay = from + 20.days + day.days
      create(:visit, user:, place: home, started_at: stay, ended_at: stay + 1.hour, duration: 3600)
    end
    5.times { |day| trip(entrance, work, day:, waypoints: [[13.40, 52.5009], [13.44, 52.5009]]) }
    zone = Maps::PrivacyZoneMasker::Circle.new(lon: 13.40, lat: 52.50, radius: 60)

    routes = detect(masker: Maps::PrivacyZoneMasker.new(user, circles: [zone]))

    expect(routes.flat_map { [it.origin_place_id, it.destination_place_id] }).not_to include(home.id)
  end

  it 'groups every trip of a busy route while comparing paths only with some of its trips' do
    6.times { |day| trip(home, work, day:, waypoints: straight) }
    trip(home, work, day: 6, waypoints: detour)

    route = detect(reference_limit: 3).first

    expect(route.trip_count).to eq(7)
    expect(route.variants.map { |variant| variant.trips.size }).to eq([6])
    expect(route.unmatched_count).to eq(1)
  end

  it 'keeps a way the user stopped taking when comparing paths only with some trips' do
    4.times { |day| trip(home, work, day:, waypoints: detour) }
    4.times { |day| trip(home, work, day: day + 4, waypoints: straight) }

    route = detect(reference_limit: 3).first

    expect(route.variants.map { |variant| variant.trips.size }).to eq([4, 4])
  end

  it 'requires a privacy zone masker' do
    expect { described_class.new(user, from:, to:) }.to raise_error(ArgumentError)
  end
end
