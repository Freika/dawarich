# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Trips::Detection::Namer do
  subject(:namer) { described_class.new(user, started_at:, ended_at:) }

  let(:user) { create(:user, settings: { 'timezone' => 'Europe/Berlin' }) }
  let(:started_at) { Time.utc(2026, 10, 12, 8) }
  let(:ended_at) { Time.utc(2026, 10, 18, 20) }

  around { |example| I18n.with_locale(:en) { example.run } }

  def point_at(time, city: nil, country: nil)
    create(:point, user:, timestamp: time.to_i, city:, country:)
  end

  it 'names a one-country trip after the city with the most days' do
    (12..14).each { |day| point_at(Time.utc(2026, 10, day, 12), city: 'Lisbon', country: 'Portugal') }
    5.times { |i| point_at(Time.utc(2026, 10, 15, 10 + i), city: 'Porto', country: 'Portugal') }

    expect(namer.call).to eq('Lisbon, Oct 2026')
  end

  it 'counts days in the user time zone' do
    user.update!(settings: { 'timezone' => 'America/New_York' })
    # Lisbon: two UTC days, one New York day. Porto: one UTC day, two New York days.
    point_at(Time.utc(2026, 10, 12, 12), city: 'Lisbon', country: 'Portugal')
    point_at(Time.utc(2026, 10, 13, 2), city: 'Lisbon', country: 'Portugal')
    point_at(Time.utc(2026, 10, 14, 1), city: 'Porto', country: 'Portugal')
    point_at(Time.utc(2026, 10, 14, 12), city: 'Porto', country: 'Portugal')

    expect(namer.call).to eq('Porto, Oct 2026')
  end

  it 'breaks a tie between cities by the one seen first' do
    point_at(Time.utc(2026, 10, 13, 12), city: 'Porto', country: 'Portugal')
    point_at(Time.utc(2026, 10, 14, 12), city: 'Lisbon', country: 'Portugal')

    expect(namer.call).to eq('Porto, Oct 2026')
  end

  it 'breaks a full tie between cities by name' do
    noon = Time.utc(2026, 10, 13, 12).to_i
    %w[Porto Lisbon Faro].each_with_index do |city, i|
      create(:point, user:, timestamp: noon, city:, country: 'Portugal', tracker_id: "device-#{i}")
    end

    expect(namer.call).to eq('Faro, Oct 2026')
  end

  context 'with a Home' do
    let(:home_place) { create(:place, user:, latitude: 52.52, longitude: 13.40, visit_radius: 100) }

    def home_point(time, latitude: 52.52)
      create(:point, user:, timestamp: time.to_i, latitude:, longitude: 13.40, city: 'Berlin', country: 'Germany')
    end

    def away_point(time)
      create(:point, user:, timestamp: time.to_i, latitude: 53.55, longitude: 10.0, city: 'Hamburg',
                     country: 'Germany')
    end

    it 'skips the cities of points within the Home radius' do
      create(:home, user:, place: home_place)
      (12..14).each { |day| home_point(Time.utc(2026, 10, day, 12)) }
      away_point(Time.utc(2026, 10, 15, 12))

      expect(namer.call).to eq('Hamburg, Oct 2026')
    end

    it 'skips the home town on the way out and back' do
      create(:home, user:, place: home_place)
      home_point(Time.utc(2026, 10, 12, 9))
      # About 5 and 11 km from Home, still in the home town.
      home_point(Time.utc(2026, 10, 12, 10), latitude: 52.57)
      away_point(Time.utc(2026, 10, 12, 20))
      away_point(Time.utc(2026, 10, 13, 8))
      home_point(Time.utc(2026, 10, 13, 12), latitude: 52.62)

      expect(namer.call).to eq('Hamburg, Oct 2026')
    end

    it 'prefers the destination over a town passed on the way out and back' do
      create(:home, user:, place: home_place)
      [Time.utc(2026, 10, 12, 10), Time.utc(2026, 10, 13, 20)].each do |time|
        create(:point, user:, timestamp: time.to_i, latitude: 52.9, longitude: 12.8, city: 'Neuruppin',
                       country: 'Germany')
      end
      [Time.utc(2026, 10, 12, 14), Time.utc(2026, 10, 12, 18), Time.utc(2026, 10, 13, 12)].each do |time|
        away_point(time)
      end

      expect(namer.call).to eq('Hamburg, Oct 2026')
    end

    it 'prefers the place stayed at over a city crossed twice with denser points' do
      create(:home, user:, place: home_place)
      [Time.utc(2026, 10, 12, 10), Time.utc(2026, 10, 13, 20)].each do |time|
        10.times do |minute|
          create(:point, user:, timestamp: (time + minute.minutes).to_i, latitude: 52.9, longitude: 12.8,
                         city: 'Neuruppin', country: 'Germany')
        end
      end
      [Time.utc(2026, 10, 12, 14), Time.utc(2026, 10, 12, 20), Time.utc(2026, 10, 13, 8), Time.utc(2026, 10, 13, 12)]
        .each { |time| away_point(time) }

      expect(namer.call).to eq('Hamburg, Oct 2026')
    end

    it "leaves out the city of the Home's place when the points at Home have none" do
      home_place.update!(city: 'Berlin')
      create(:home, user:, place: home_place)
      create(:point, user:, timestamp: Time.utc(2026, 10, 12, 9).to_i, latitude: 52.52, longitude: 13.40, city: nil)
      (12..14).each { |day| home_point(Time.utc(2026, 10, day, 12), latitude: 52.57) }
      away_point(Time.utc(2026, 10, 15, 12))

      expect(namer.call).to eq('Hamburg, Oct 2026')
    end

    it 'names an earlier trip after the town of a Home the trip never came home to' do
      create(:home, user:, place: create(:place, user:, latitude: 53.55, longitude: 10.0, city: 'Hamburg'))
      home_place.update!(city: 'Berlin')
      create(:home, user:, place: home_place, ended_on: Date.new(2026, 12, 1))
      home_point(Time.utc(2026, 10, 12, 9))
      create(:point, user:, timestamp: Time.utc(2026, 10, 13, 12).to_i, latitude: 53.60, longitude: 10.0,
                     city: 'Hamburg', country: 'Germany')

      expect(namer.call).to eq('Hamburg, Oct 2026')
    end

    it 'can name a trip after a town close to Home' do
      create(:home, user:, place: home_place)
      home_point(Time.utc(2026, 10, 12, 9))
      (12..14).each do |day|
        create(:point, user:, timestamp: Time.utc(2026, 10, day, 12).to_i, latitude: 52.40, longitude: 13.06,
                       city: 'Potsdam', country: 'Germany')
      end
      away_point(Time.utc(2026, 10, 15, 12))

      expect(namer.call).to eq('Potsdam, Oct 2026')
    end

    it 'reads the dates of a Home in the user time zone' do
      create(:home, user:, place: home_place, started_on: Date.new(2026, 10, 13))
      # 13 October in Berlin, still 12 October in UTC.
      home_point(Time.utc(2026, 10, 12, 22, 30))
      home_point(Time.utc(2026, 10, 14, 12), latitude: 52.57)
      away_point(Time.utc(2026, 10, 15, 12))

      expect(namer.call).to eq('Hamburg, Oct 2026')
    end

    it 'falls back to the country when every city is at home' do
      create(:home, user:, place: home_place)
      home_point(Time.utc(2026, 10, 13, 12))

      expect(namer.call).to eq('Germany, Oct 2026')
    end

    it 'keeps the cities of a Home the user had moved out of' do
      create(:home, user:, place: home_place, ended_on: Date.new(2026, 9, 30))
      (12..14).each { |day| home_point(Time.utc(2026, 10, day, 12)) }
      away_point(Time.utc(2026, 10, 15, 12))

      expect(namer.call).to eq('Berlin, Oct 2026')
    end
  end

  it 'lists up to three countries in order of arrival' do
    %w[Portugal Spain France Italy].each_with_index do |country, i|
      point_at(Time.utc(2026, 10, 12 + i, 12), city: "City #{i}", country:)
    end

    expect(namer.call).to eq('Portugal, Spain, France, Oct 2026')
  end

  it 'names a one-country trip without cities after the country' do
    point_at(Time.utc(2026, 10, 13, 12), country: 'Portugal')

    expect(namer.call).to eq('Portugal, Oct 2026')
  end

  it 'ignores points outside the period' do
    point_at(Time.utc(2026, 10, 11, 12), city: 'Berlin', country: 'Germany')

    expect(namer.call).to eq('Trip, 12–18 Oct 2026')
  end

  it 'falls back to the date range when nothing is known' do
    expect(namer.call).to eq('Trip, 12–18 Oct 2026')
    expect(namer.call).to eq(namer.fallback)
  end

  it 'spells out both months and both years when the range crosses them' do
    expect(described_class.new(user, started_at: Time.utc(2026, 10, 28, 12),
                                     ended_at: Time.utc(2026, 11, 3, 12)).fallback)
      .to eq('Trip, 28 Oct – 3 Nov 2026')
    expect(described_class.new(user, started_at: Time.utc(2025, 12, 28, 12),
                                     ended_at: Time.utc(2026, 1, 3, 12)).fallback)
      .to eq('Trip, 28 Dec 2025 – 3 Jan 2026')
  end

  it 'takes the dates in the user time zone' do
    namer = described_class.new(user, started_at: Time.utc(2026, 10, 31, 23, 30), ended_at: Time.utc(2026, 11, 3, 12))
    point_at(Time.utc(2026, 11, 2, 12), country: 'Portugal')

    expect(namer.fallback).to eq('Trip, 1–3 Nov 2026')
    expect(namer.call).to eq('Portugal, Nov 2026')
  end

  it 'writes one full date when the trip starts and ends on the same local day' do
    namer = described_class.new(user, started_at: Time.utc(2026, 10, 12, 0), ended_at: Time.utc(2026, 10, 12, 20))

    I18n.with_locale(:zh) { expect(namer.fallback).to eq('旅行，2026年10月12日') }
  end

  it 'uses the current locale' do
    I18n.with_locale(:de) { expect(namer.fallback).to eq('Reise, 12.–18. Okt 2026') }
  end
end
