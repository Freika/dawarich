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
    expect(hidden.stamps.pluck(:first)).to all(be(false))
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
