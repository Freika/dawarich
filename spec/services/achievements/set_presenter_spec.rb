# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Achievements::SetPresenter do
  def presenter(key, earned: {}, celebrated: {})
    described_class.new(
      definition: Achievements::Registry.find(key),
      state: { 'earned' => earned, 'celebrated' => celebrated }
    )
  end

  def presenter_in(key, timezone:, earned: {})
    described_class.new(
      definition: Achievements::Registry.find(key),
      state: { 'earned' => earned },
      timezone: timezone
    )
  end

  describe 'scoping the global state to one set' do
    it 'ignores earned codes belonging to other sets' do
      set = presenter('country_de', earned: { 'DE-BY' => '2026-05-01', 'FR' => '2026-06-01',
                                              'US-CA' => '2026-06-02' })

      expect(set.earned.keys).to eq(['DE-BY'])
      expect(set.earned_count).to eq(1)
    end
  end

  describe 'a gridded country' do
    it 'reports partial progress' do
      set = presenter('country_de', earned: { 'DE-BY' => '2026-05-01', 'DE-SN' => '2026-05-02' })

      expect(set.percent).to eq(13)
      expect(set).not_to be_locked
      expect(set).not_to be_completed
      expect(set.earned_label).to eq('2/16 regions')
    end

    it 'reports completion dated at the last region' do
      earned = Achievements::Registry.find('country_de').region_codes.index_with { '2026-05-01' }
      set = presenter('country_de', earned: earned.merge('DE-BY' => '2026-07-20'))

      expect(set).to be_completed
      expect(set.completed_on).to eq(Date.new(2026, 7, 20))
      expect(set.earned_label).to eq('Unlocked · 20 Jul 2026')
    end

    it 'renders the completion date with the date preset' do
      earned = Achievements::Registry.find('country_de').region_codes.index_with { '2026-07-20' }
      set = Users::DateTimePreferences.with(Users::DateTimePreferences.new(date_format: 'dd.mm.yyyy')) do
        presenter('country_de', earned: earned).earned_label
      end

      expect(set).to eq('Unlocked · 20.07.2026')
    end

    it 'renders timestamp dates in the user timezone' do
      earned = Achievements::Registry.find('country_de').region_codes.index_with { '2026-07-20T00:30:00Z' }
      set = presenter_in('country_de', timezone: 'Pacific Time (US & Canada)', earned: earned)

      expect(set.completed_on).to eq(Date.new(2026, 7, 19))
      expect(set.earned_label).to eq('Unlocked · 19 Jul 2026')
    end

    it 'is locked with nothing earned' do
      expect(presenter('country_de')).to be_locked
      expect(presenter('country_de').earned_label).to eq('Locked')
    end
  end

  describe 'a set awarded before it gained a region' do
    let(:awarded_at) { Time.utc(2026, 6, 1, 12) }
    let(:earned) { Achievements::Registry.find('country_it').region_codes.excluding('IT-23').index_with { '2026-05-01' } }

    def awarded(key)
      described_class.new(
        definition: Achievements::Registry.find(key),
        state: { 'earned' => earned.merge('IT' => '2026-05-01') },
        awards: { 'country_it' => awarded_at }
      )
    end

    it 'stays completed, dated at the award' do
      set = awarded('country_it')

      expect(set).to be_completed
      expect(set.percent).to eq(100)
      expect(set.completed_on).to eq(Date.new(2026, 6, 1))
      expect(set.earned_label).to eq('Unlocked · 1 Jun 2026')
      expect(set.card_attributes[:metric_label]).to eq('19/20 regions')
    end

    it 'stays completed on its continent card' do
      italy = awarded('continent_europe').region_cards.find { |card| card[:name] == 'Italy' }

      expect(italy[:completed]).to be(true)
      expect(italy[:earned_label]).to eq('Unlocked · 1 Jun 2026')
    end

    it 'is not completed without the award' do
      set = presenter('country_it', earned: earned)

      expect(set).not_to be_completed
      expect(set.earned_label).to eq('19/20 regions')
    end
  end

  describe 'a flat country' do
    it 'completes on a single country code' do
      set = presenter('country_lu', earned: { 'LU' => '2026-05-01' })

      expect(set).to be_flat
      expect(set.target).to eq(1)
      expect(set).to be_completed
      expect(set.percent).to eq(100)
    end
  end

  describe 'a continent' do
    it 'counts its member countries' do
      set = presenter('continent_europe', earned: { 'DE' => '2026-05-01', 'FR' => '2026-05-02',
                                                    'DE-BY' => '2026-05-01' })

      expect(set.level).to eq(:country)
      expect(set.earned_count).to eq(2)
      expect(set.total).to eq(50)
    end

    it 'builds country child cards from the country definitions' do
      set = presenter('continent_europe', earned: { 'DE' => '2026-05-01' })
      germany = set.region_cards.find { |card| card[:name] == 'Germany' }

      expect(germany[:key]).to eq('country_de')
      expect(germany[:map_lat]).to be_within(0.5).of(51.087)
    end

    it 'shows a gridded country at its own subdivision progress, not merely visited' do
      set = presenter('continent_europe', earned: { 'DE' => '2026-05-01', 'DE-BY' => '2026-05-02',
                                                    'DE-SN' => '2026-05-03', 'DE-BE' => '2026-05-04' })
      germany = set.region_cards.find { |card| card[:name] == 'Germany' }

      expect(germany[:percent]).to eq(19)
      expect(germany[:completed]).to be(false)
      expect(germany[:locked]).to be(false)
      expect(germany[:earned_label]).to eq('3/16 regions')
    end

    it 'marks a visited country with no earned subdivisions as visited, not locked' do
      set = presenter('continent_europe', earned: { 'DE' => '2026-05-01' })
      germany = set.region_cards.find { |card| card[:name] == 'Germany' }

      expect(germany[:locked]).to be(false)
      expect(germany[:completed]).to be(false)
      expect(germany[:earned_label]).to eq('Visited')
    end

    it 'completes a gridded country only when every subdivision is earned' do
      all = Achievements::Registry.find('country_de').region_codes.index_with { '2026-05-01' }
      set = presenter('continent_europe', earned: all.merge('DE' => '2026-05-01'))
      germany = set.region_cards.find { |card| card[:name] == 'Germany' }

      expect(germany[:completed]).to be(true)
      expect(germany[:percent]).to eq(100)
    end

    it 'still completes a flat country on its own code' do
      set = presenter('continent_europe', earned: { 'LU' => '2026-05-01' })
      luxembourg = set.region_cards.find { |card| card[:name] == 'Luxembourg' }

      expect(luxembourg[:completed]).to be(true)
      expect(luxembourg[:percent]).to eq(100)
    end

    it 'leaves flat countries unlinked' do
      set = presenter('continent_europe')
      luxembourg = set.region_cards.find { |card| card[:name] == 'Luxembourg' }

      expect(luxembourg[:key]).to be_nil
    end

    it 'exposes the achievement key of a flat (leaf) country for sharing' do
      set = presenter('continent_europe')
      luxembourg = set.region_cards.find { |card| card[:name] == 'Luxembourg' }
      germany = set.region_cards.find { |card| card[:name] == 'Germany' }

      expect(luxembourg[:share_key]).to eq('country_lu')
      expect(germany[:share_key]).to be_nil
    end
  end

  describe 'a world tier' do
    it 'measures against the threshold, not the universe' do
      earned = { 'DE' => '2026-01-01', 'FR' => '2026-02-01', 'IT' => '2026-03-01',
                 'ES' => '2026-04-01', 'PT' => '2026-05-01', 'NL' => '2026-06-01' }
      set = presenter('border_hopper', earned: earned)

      expect(set.target).to eq(5)
      expect(set).to be_completed
      expect(set.display_count).to eq(5)
      expect(set.completed_on).to eq(Date.new(2026, 5, 1))
    end
  end

  describe 'a thematic collection' do
    it 'dates completion from its last visited country without requiring subdivision awards' do
      set = presenter('thematic_baltics_v1', earned: {
                        'EE' => '2026-05-01', 'LV' => '2026-05-02', 'LT' => '2026-05-03',
                        'DE' => '2026-06-01'
                      })

      expect(set).to be_completed
      expect(set.completed_on).to eq(Date.new(2026, 5, 3))
      expect(set.region_cards).to all(include(completed: true, percent: 100))
    end

    it 'outlines only the unvisited countries without changing the collection frame' do
      create(:country, iso_a2: 'EE', geom: 'MULTIPOLYGON (((24 58, 24 59, 25 59, 25 58, 24 58)))')
      create(:country, iso_a2: 'LV', geom: 'MULTIPOLYGON (((24 56, 24 57, 25 57, 25 56, 24 56)))')
      create(:country, iso_a2: 'LT', geom: 'MULTIPOLYGON (((24 54, 24 55, 25 55, 25 54, 24 54)))')

      shape = presenter('thematic_baltics_v1', earned: { 'EE' => '2026-05-01' }).card_attributes[:silhouette]

      expect(shape[:viewbox].split.map(&:to_f)).to eq([24, -59, 1, 5])
      expect(shape[:unvisited_path].scan(/M/).size).to eq(2)
      expect(shape[:unvisited_path]).not_to include('-58', '-59')
      expect(presenter('thematic_baltics_v1', earned: %w[EE LV LT].index_with { '2026-05-01' })
               .card_attributes[:silhouette][:unvisited_path]).to be_nil
    end
  end

  describe 'subdivision child cards' do
    before do
      create(:region, code: 'DE-BY', geom: 'MULTIPOLYGON (((11 48, 11 49, 12 49, 12 48, 11 48)))')
    end

    it 'centres a child on its own geometry' do
      set = presenter('country_de', earned: { 'DE-BY' => '2026-05-01' })
      bavaria = set.region_cards.find { |card| card[:name] == 'Bavaria' }

      expect(bavaria[:map_lat]).to be_within(0.01).of(48.5)
      expect(bavaria[:map_lon]).to be_within(0.01).of(11.5)
      expect(bavaria[:earned_label]).to eq('Unlocked · 1 May 2026')
    end
  end

  describe '#celebrate?' do
    let(:all_earned) { Achievements::Registry.find('country_de').region_codes.index_with { '2026-07-19' } }

    it 'is true when completed and not yet celebrated' do
      expect(presenter('country_de', earned: all_earned)).to be_celebrate
    end

    it 'is false once the key is recorded as celebrated' do
      set = presenter('country_de', earned: all_earned, celebrated: { 'country_de' => '2026-07-20T10:00:00Z' })

      expect(set).not_to be_celebrate
    end

    it 'is false while in progress' do
      expect(presenter('country_de', earned: { 'DE-BY' => '2026-05-01' })).not_to be_celebrate
    end
  end

  describe '#card_attributes' do
    it 'selects the continent artwork frame rather than the member countries full extent' do
      allow(Achievements::RegionSilhouettes).to receive(:collection).and_return(nil)

      presenter('continent_europe').card_attributes

      expect(Achievements::RegionSilhouettes).to have_received(:collection).with(
        codes: Achievements::Registry.find('continent_europe').region_codes,
        key: 'continent_europe'
      )
    end

    it 'returns plain locals for the card partial' do
      set = presenter('country_de', earned: { 'DE-BY' => '2026-05-01', 'DE-SN' => '2026-05-02' })

      expect(set.card_attributes).to include(
        name: 'Germany Explorer',
        description: 'Spend time in all 16 regions of Germany.',
        rarity: 'Rare',
        place: 'Germany',
        percent: 13,
        completed: false,
        locked: false,
        earned_label: '2/16 regions'
      )
      expect(set.card_attributes[:map_zoom]).to be_positive
    end
  end
end
