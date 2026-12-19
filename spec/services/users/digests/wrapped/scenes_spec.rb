# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::Wrapped::Scenes do
  subject(:scenes) { described_class.new(digest, distance_unit: 'km') }

  let(:digest) { build(:users_digest, year: 2026, year_over_year: {}, travel_patterns: {}) }

  def keys(list) = list.map { _1[:key] }

  describe '#eligible?' do
    it 'is eligible with distance and countries' do
      expect(scenes).to be_eligible
    end

    it 'is not eligible without countries' do
      digest.toponyms = []
      expect(scenes).not_to be_eligible
    end

    it 'is eligible from visited country codes when no toponyms were geocoded' do
      digest.toponyms = []
      digest.travel_patterns = { 'visited_country_codes' => %w[DE FR] }

      expect(scenes).to be_eligible
    end

    it 'is not eligible without distance' do
      digest.distance = 0
      expect(scenes).not_to be_eligible
    end
  end

  describe '#all' do
    it 'omits scenes without data and keeps the summary last' do
      expect(keys(scenes.all)).to eq(%i[distance countries cities busiest_month summary])
    end

    it 'returns key, title, value and detail strings for every scene' do
      expect(scenes.all.map(&:keys).uniq).to eq([%i[key title value detail]])
      expect(scenes.all.flat_map { _1.values_at(:title, :value, :detail) }).to all(be_a(String))
    end

    it 'formats the distance in the requested unit with a comparison' do
      scene = scenes.all.first

      expect(scene).to include(value: '500 km', detail: digest.distance_comparison_text)
    end

    it 'converts the distance to miles' do
      scene = described_class.new(digest, distance_unit: 'mi').all.first

      expect(scene[:value]).to eq('311 mi')
    end

    it 'shows the country and city counts' do
      by_key = scenes.all.index_by { _1[:key] }

      expect(by_key[:countries][:value]).to eq('3')
      expect(by_key[:cities][:value]).to eq('5')
    end

    it 'prefers first-time counts in the detail' do
      countries = scenes.all.find { _1[:key] == :countries }

      expect(countries[:detail]).to eq('1 new this year')
    end

    it 'falls back to the all-time total when nothing is new' do
      digest.first_time_visits = {}
      countries = scenes.all.find { _1[:key] == :countries }

      expect(countries[:detail]).to eq('10 in total')
    end

    it 'omits a smaller all-time total when this year also includes countries from map codes' do
      digest.toponyms = []
      digest.first_time_visits = {}
      digest.travel_patterns = { 'visited_country_codes' => %w[DE FR] }
      digest.all_time_stats = { 'total_countries' => 1 }

      expect(scenes.all.find { |scene| scene[:key] == :countries }).to include(value: '2', detail: '')
    end

    it 'omits countries and cities when their counts are zero' do
      digest.toponyms = []

      expect(keys(scenes.all)).not_to include(:countries, :cities)
    end

    context 'without reverse geocoding' do
      before do
        digest.toponyms = []
        digest.travel_patterns = { 'visited_country_codes' => %w[DE FR] }
      end

      it 'counts countries from the visited country codes and hides the cities scene' do
        list = scenes.all

        expect(keys(list)).to eq(%i[distance countries busiest_month summary])
        expect(list.find { _1[:key] == :countries }[:value]).to eq('2')
        expect(list.last[:detail]).to eq('500 km · 2 countries')
      end
    end

    it 'names the busiest month and its distance' do
      scene = scenes.all.find { _1[:key] == :busiest_month }

      expect(scene).to include(value: 'March', detail: '60 km')
    end

    it 'localizes the busiest month name' do
      scene = I18n.with_locale(:de) { scenes.all.find { _1[:key] == :busiest_month } }

      expect(scene[:value]).to eq('März')
    end

    it 'omits the busiest month when every month is zero' do
      digest.monthly_distances = (1..12).to_h { [_1.to_s, '0'] }

      expect(keys(scenes.all)).not_to include(:busiest_month)
    end

    it 'adds the year-over-year scene when a previous year exists' do
      digest.year_over_year = { 'previous_year' => 2025, 'distance_change_percent' => 15,
                                'countries_change' => 1, 'cities_change' => -2 }
      scene = scenes.all.find { _1[:key] == :year_over_year }

      expect(scene).to include(title: 'Compared with 2025', value: '+15%', detail: 'Countries +1 · Cities -2')
    end

    it 'places the year-over-year scene before the summary' do
      digest.year_over_year = { 'previous_year' => 2025, 'distance_change_percent' => 15 }

      expect(keys(scenes.all).last(2)).to eq(%i[year_over_year summary])
    end

    describe 'transport scene' do
      before do
        digest.travel_patterns = {
          'activity_breakdown' => {
            'stationary' => { 'duration' => 9_000, 'percentage' => 50 },
            'walking' => { 'duration' => 3_000, 'percentage' => 20 },
            'driving' => { 'duration' => 4_000, 'percentage' => 15 },
            'cycling' => { 'duration' => 1_000, 'percentage' => 8 },
            'train' => { 'duration' => 500, 'percentage' => 4 }
          }
        }
      end

      it 'shows the top three modes without stationary' do
        scene = scenes.all.find { _1[:key] == :transport }

        expect(scene).to include(value: 'Walking 20%', detail: 'Driving 15% · Cycling 8%')
      end

      it 'sits between the busiest month and the summary' do
        expect(keys(scenes.all)).to eq(%i[distance countries cities busiest_month transport summary])
      end

      it 'is omitted when only stationary time remains' do
        digest.travel_patterns = { 'activity_breakdown' => { 'stationary' => { 'percentage' => 100 } } }

        expect(keys(scenes.all)).not_to include(:transport)
      end
    end

    describe 'summary scene' do
      it 'condenses the year' do
        summary = scenes.all.last

        expect(summary).to include(key: :summary, title: 'Your year in short', value: '2026',
                                   detail: '500 km · 3 countries · 5 cities')
      end
    end
  end

  describe '#public' do
    before do
      digest.year_over_year = { 'previous_year' => 2025, 'distance_change_percent' => 15 }
      digest.travel_patterns = { 'activity_breakdown' => { 'walking' => { 'percentage' => 60 } } }
    end

    let(:defaults) { Users::Digest::WRAPPED_VISIBILITY_DEFAULTS }

    it 'keeps every scene when everything is visible' do
      expect(keys(scenes.public(defaults))).to eq(keys(scenes.all))
    end

    it 'drops countries and cities when counts are off' do
      expect(keys(scenes.public(defaults.merge('counts' => false)))).not_to include(:countries, :cities)
    end

    it 'drops the distance when distance is off' do
      expect(keys(scenes.public(defaults.merge('distance' => false)))).not_to include(:distance)
    end

    it 'drops transport when transport is off' do
      expect(keys(scenes.public(defaults.merge('transport' => false)))).not_to include(:transport)
    end

    it 'drops year over year when it is off' do
      expect(keys(scenes.public(defaults.merge('year_over_year' => false)))).not_to include(:year_over_year)
    end

    it 'leaves hidden figures out of the summary' do
      summary = scenes.public(defaults.merge('distance' => false, 'counts' => false)).last

      expect(summary).to include(key: :summary, value: '2026', detail: '')
    end

    it 'keeps country and city deltas out of the year-over-year detail when counts are off' do
      digest.year_over_year = { 'previous_year' => 2025, 'distance_change_percent' => 15,
                                'countries_change' => 1, 'cities_change' => -2 }
      scene = scenes.public(defaults.merge('counts' => false)).find { _1[:key] == :year_over_year }

      expect(scene).to include(value: '+15%', detail: '')
    end

    it 'fails closed when no visibility is given' do
      list = scenes.public({})

      expect(keys(list)).to eq(%i[busiest_month summary])
      expect(list.map { _1[:detail] }).to all(eq(''))
    end

    it 'never exposes the busiest month distance when distance is off' do
      scene = scenes.public(defaults.merge('distance' => false)).find { _1[:key] == :busiest_month }

      expect(scene[:detail]).to eq('')
    end
  end
end
