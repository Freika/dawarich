# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::Wrapped::Passport do
  let(:digest) { create(:users_digest, year: 2025) }
  let(:defaults) { Users::Digest::WRAPPED_VISIBILITY_DEFAULTS }

  def passport(visibility = nil)
    described_class.new(digest, distance_unit: 'km', visibility:)
  end

  it 'stamps every visited country for the owner, with cities and days' do
    germany = passport.stamps.find { |stamp| stamp[:country] == 'Germany' }

    expect(passport.stamps.pluck(:country)).to contain_exactly('Germany', 'France', 'Spain')
    expect(germany[:cities]).to include('Berlin')
    expect(germany[:days]).to eq(7)
  end

  it 'keeps each group of six stamps together with its list of places' do
    places = 7.times.map { |i| { 'country' => "Country #{i}", 'cities' => [{ 'city' => "City #{i}" }] } }
    digest.update!(toponyms: places)

    pages = passport.pages(include_summary: false)

    expect(pages.first(4).map(&:first)).to eq(%i[stamps entries stamps entries])
    expect(pages[0].last.size).to eq(6)
    expect(pages[1].last).to eq(pages[0].last)
    expect(pages[2].last.pluck(:country)).to eq(['Country 6'])
    expect(pages[3].last).to eq(pages[2].last)
  end

  it 'keeps city names and days off the public stamps by default' do
    stamps = passport(defaults).stamps

    expect(stamps.flat_map { |stamp| stamp[:cities] }).to be_empty
    expect(stamps.pluck(:days)).to all(be_nil)
  end

  it 'marks first entries only while the owner shows the counts', :aggregate_failures do
    create(:country, name: 'Spain', iso_a2: 'ES', iso_a3: 'ESP')

    shown = passport(defaults)
    hidden = passport(defaults.merge('counts' => false))

    expect(shown.stamps.find { |stamp| stamp[:country] == 'Spain' }[:first]).to be(true)
    expect(shown.first_time_codes).to contain_exactly('ES')
    expect(shown.stamps.find { |stamp| stamp[:country] == 'Spain' }[:ink]).to eq('red')
    expect(hidden.stamps.pluck(:first)).to all(be(false))
    expect(hidden.stamps.pluck(:ink)).to all(eq('blue'))
    expect(hidden.first_time_codes).to be_empty
  end

  it 'names no countries when the public map is hidden' do
    expect(passport(defaults.merge('map' => false)).stamps).to be_empty
  end

  it 'lists chosen city names on their own when the map is hidden' do
    hidden_map = passport(defaults.merge('map' => false, 'city_names' => true))

    expect(hidden_map.loose_cities).to include('Berlin')
    expect(passport(defaults.merge('city_names' => true)).loose_cities).to be_empty
  end

  it 'keeps the same three cities per stamp when the public map is hidden' do
    cities = %w[Berlin Hamburg Bremen Bonn].map { |name| { 'city' => name } }
    digest.update!(toponyms: [{ 'country' => 'Germany', 'cities' => cities }])

    expect(passport(defaults.merge('map' => false, 'city_names' => true)).loose_cities)
      .to eq(%w[Berlin Hamburg Bremen])
  end

  it 'stamps countries identified only by their codes while the map is visible' do
    create(:country, name: 'Spain', iso_a2: 'ES', iso_a3: 'ESP')
    digest.update!(toponyms: [], travel_patterns: { 'visited_country_codes' => ['ES'] })

    expect(passport.stamps).to contain_exactly(include(country: 'Spain', cities: [], first: true))
    expect(passport(defaults.merge('map' => false)).stamps).to be_empty
  end

  it 'counts each country once across names and map codes in the passport and share card' do
    create(:country, name: 'Germany', iso_a2: 'DE', iso_a3: 'DEU')
    create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA')
    digest.update!(toponyms: [{ 'country' => 'Germany', 'cities' => [{ 'city' => 'Berlin' }] }],
                   travel_patterns: { 'visited_country_codes' => %w[DE FR] })

    expect(passport.stamps.pluck(:country)).to eq(%w[Germany France])
    expect(passport.stamps.first[:cities]).to eq(['Berlin'])
    expect(passport.countries_count).to eq(2)
    scenes = Users::Digests::Wrapped::Scenes.new(digest, distance_unit: 'km').public(defaults)
    expect(scenes.last[:detail]).to include('2 countries')
    expect(scenes.find { |scene| scene[:key] == :countries }[:value]).to eq('2')
  end

  it 'never invents a visit to a territory that shares a country code' do
    base = 'US Naval Base Guantanamo Bay'
    usa = 'United States of America'
    create(:country, name: base, iso_a2: 'US', iso_a3: 'USA')
    create(:country, name: usa, iso_a2: 'US', iso_a3: 'USA')
    digest.update!(travel_patterns: { 'visited_country_codes' => ['US'] }, toponyms: [])

    expect(passport.stamps.pluck(:country)).to eq([usa])
    expect(passport.countries_count).to eq(1)
    digest.update!(toponyms: [{ 'country' => base, 'cities' => [] }])
    expect(passport.stamps.pluck(:country)).to eq([base])
    digest.update!(toponyms: [{ 'country' => 'United States', 'cities' => [] }])
    expect(passport.stamps.pluck(:country)).to eq([usa])
    card = Users::Digests::Wrapped::Card.new(digest, format: :story, distance_unit: 'km')
    expect(card.svg.upcase).not_to include('GUANTANAMO')
  end

  it 'leaves the distance out when the owner hid it' do
    hidden = passport(defaults.merge('distance' => false))

    expect(hidden.distance).to be_nil
    expect(hidden.mrz.join).not_to include('KM')
  end

  it 'writes two machine-readable lines of 44 characters' do
    expect(passport.mrz).to all(have_attributes(length: 44))
  end

  it 'shows the monthly log only when the owner turned it on' do
    expect(passport(defaults).months).to be_empty
    expect(passport(defaults.merge('monthly' => true)).months).not_to be_empty
  end
end
