# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::Wrapped::Awards do
  subject(:awards) { described_class.new(user, 2025).call }

  let(:user) { create(:user, settings: { 'timezone' => 'Europe/Berlin' }) }
  let(:state) { Achievements::Progress.exploration_for(user) }

  def publish_collection
    Achievements::CollectionState.for_user!(user.id).update!(
      completed_at: Time.current, published_dataset_id: Exploration::Geography.current&.id,
      timezone_version: Achievements::LocationTimezone.version,
      privacy_fingerprint: Achievements::PrivacyFingerprint.call(user)
    )
  end

  it 'uses the local year, without requiring an unlock notification' do
    state.update!(state: { 'earned' => { 'DE' => '2024-12-31T23:15:00Z', 'IT' => '2025-12-31T23:15:00Z' } })

    expect(awards[:total]).to eq(1)
    expect(awards[:featured]).to include(code: 'DE', date: Date.new(2025, 1, 1))
  end

  it 'shows no spread when the user has disabled achievements' do
    user.update!(settings: user.settings.merge('achievements_enabled' => false))
    state.update!(state: { 'earned' => { 'DE' => '2025-12-31T13:15:00Z' } })

    expect(awards).to be_nil
  end

  it 'shows a set in the year it was completed even after a later import' do
    state.update!(state: { 'earned' => { 'BE' => '2023-01-01T10:00:00Z', 'NL' => '2024-02-01T10:00:00Z',
                                         'LU' => '2025-03-01T10:00:00Z' } })
    benelux = Achievements::Registry.find('thematic_benelux_v1')
    user.user_achievements.create!(achievement_key: benelux.key, earned_at: Time.utc(2026, 3, 1))
    user.user_achievements.create!(achievement_key: 'country_lu', earned_at: Time.utc(2025, 3, 1))

    expect(awards[:total]).to eq(2)
    expect([awards[:featured], *awards[:others]].pluck(:name)).to include('Benelux')
  end

  it 'selects the level actually reached that year and ignores revoked and unrelated cards' do
    data = { 'name' => 'Tokyo', 'levels' => { '1' => '2025-07-01T12:00:00Z', '2' => '2026-03-01T12:00:00Z' } }
    card = { series: 'city', subject_key: 'one', level: 2, data: }
    Achievements::Collectible.create!(**card, user:)
    Achievements::Collectible.create!(**card, user: create(:user))
    Achievements::Collectible.create!(**card.merge(subject_key: 'two'), user:, revoked_at: Time.current)

    expect(awards[:total]).to eq(1)
    expect(awards[:featured]).to include(rarity: 'Common', date: Date.new(2025, 7, 1))
  end

  it 'uses only publishable collectibles and privacy-filtered dates on shared passports' do
    visibility = { 'achievements' => true, 'dates' => true, 'map' => true }
    private_data = { 'name' => 'Private', 'levels' => { '1' => '2025-01-01T12:00:00Z' } }
    public_data = { 'name' => 'Public', 'progress' => 1, 'levels' => { '1' => '2025-02-02T12:00:00Z' } }
    data = private_data.merge('public' => public_data, 'privacy_fingerprint' => Achievements::PrivacyFingerprint.call(user))
    user.achievement_collectibles.create!(series: 'park', subject_key: 'park', level: 1, data:)
    user.achievement_collectibles.create!(series: 'city', subject_key: 'city', level: 1, data: private_data)

    expect(described_class.new(user, 2025, visibility:).call).to be_nil

    publish_collection
    shared = described_class.new(user, 2025, visibility:).call
    expect(shared[:total]).to eq(1)
    expect(shared[:featured][:name]).to include('Public')
    expect(shared[:featured][:date]).to eq(Date.new(2025, 2, 2))
  end

  it 'keeps saved place labels private and respects the city names switch' do
    city = user.achievement_city_selections.create!(territory_code: 'test')
    place = Achievements::Selection.create!(user:, place: create(:place, user:))
    data = { 'name' => 'Tokyo', 'levels' => { '1' => '2025-03-03T11:00:00Z' } }
    user.achievement_collectibles.create!(series: 'city', subject_key: 'one', level: 1, data:, city_selection: city)
    user.achievement_collectibles.create!(series: 'return', subject_key: 'two', level: 1, selection: place,
                                          data: data.merge('name' => 'Home address'))
    publish_collection

    visibility = { 'achievements' => true, 'map' => true }
    shared = described_class.new(user, 2025, visibility:).call
    expect(shared[:total]).to eq(2)
    expect(shared.to_json).not_to match(/Tokyo|Home address|2025-03-03|collectible-city-one|collectible-return-two/)
    expect([shared[:featured], *shared[:others]].pluck(:shape)).to include(Achievements::GlobeArtwork.neutral)

    named = described_class.new(user, 2025, visibility: visibility.merge('city_names' => true)).call
    expect(named.to_json).to include('Tokyo')
    expect(named.to_json).not_to include('Home address')

    mapless = described_class.new(user, 2025, visibility: visibility.merge('city_names' => true, 'map' => false)).call
    expect(mapless.to_json).not_to include('collectible-city-one')
  end

  it 'uses the collection seed and artwork for each selected country, region and collectible' do
    state.update!(state: { 'earned' => %w[DE DE-BE].index_with('2025-03-01T10:00:00Z') })
    data = { 'levels' => { '1' => '2025-04-04T11:00:00Z' } }
    card = user.achievement_collectibles.create!(series: 'return', subject_key: 'home', level: 1, data:)
    cards = [awards[:featured], *awards[:others]].index_by { |award| award[:geography_key] }

    expect(cards.keys).to contain_exactly('country_de', 'DE-BE', 'collectible-return-home')
    expect(cards['collectible-return-home'][:shape]).to eq(Achievements::SeriesArtwork.call(card))
  end

  it 'limits artwork to five highlights and retains the full count' do
    state.update!(state: { 'earned' => %w[DE FR IT ES PT JP CA].index_with('2025-01-10T12:00:00Z') })

    expect(awards[:total]).to eq(7)
    expect(awards[:others].size).to eq(4)
  end
end
