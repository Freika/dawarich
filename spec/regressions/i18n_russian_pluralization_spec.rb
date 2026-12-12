# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Russian I18n pluralization' do
  def more_countries(count)
    I18n.t('insights.country_ribbon.more_countries', count:, locale: :ru)
  end

  it 'uses the Russian one, few and many forms' do
    expect(more_countries(1)).to eq('ещё +1 страна')
    expect(more_countries(21)).to eq('ещё +21 страна')
    expect(more_countries(3)).to eq('ещё +3 страны')
    expect(more_countries(22)).to eq('ещё +22 страны')
    expect(more_countries(5)).to eq('ещё +5 стран')
    expect(more_countries(11)).to eq('ещё +11 стран')
    expect(more_countries(12)).to eq('ещё +12 стран')
  end

  it 'uses the Russian forms in Rails time distances' do
    I18n.with_locale(:ru) do
      expect(ActionController::Base.helpers.distance_of_time_in_words(0, 3.minutes)).to eq('3 минуты')
      expect(ActionController::Base.helpers.distance_of_time_in_words(0, 5.minutes)).to eq('5 минут')
      expect(ActionController::Base.helpers.distance_of_time_in_words(0, 21.minutes)).to eq('21 минута')
    end
  end

  it 'maps counts to CLDR Russian plural categories' do
    rule = I18n.t('i18n.plural.rule', locale: :ru, resolve: false)

    expect([1, 21, 101, -31].map(&rule)).to all(eq(:one))
    expect([2, 4, 22, 104, -3].map(&rule)).to all(eq(:few))
    expect([0, 5, 11, 12, 14, 25, 111, 112].map(&rule)).to all(eq(:many))
    expect([1.5, '5'].map(&rule)).to all(eq(:other))
  end

  it 'gives every Russian count key a few and a many form' do
    I18n.with_locale(:ru) do
      expect(I18n.t('trips.trip.country_count', count: 3)).to eq('3 страны')
      expect(I18n.t('trips.trip.country_count', count: 5)).to eq('5 стран')
      expect(I18n.t('places.drawer.visit_count', count: 2)).to eq('2 посещения')
      expect(I18n.t('places.drawer.visit_count', count: 7)).to eq('7 посещений')
    end
  end
end
