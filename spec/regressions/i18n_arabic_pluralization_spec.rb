# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Arabic I18n pluralization' do
  it 'maps counts to CLDR Arabic plural categories' do
    rule = I18n.t('i18n.plural.rule', locale: :ar, resolve: false)

    expect(rule.call(0)).to eq(:zero)
    expect(rule.call(1)).to eq(:one)
    expect(rule.call(2)).to eq(:two)
    expect([3, 10, 103, 110].map(&rule)).to all(eq(:few))
    expect([11, 99, 111, 199].map(&rule)).to all(eq(:many))
    expect([100, 101, 102, 200, 1000].map(&rule)).to all(eq(:other))
    expect([1.5, '5'].map(&rule)).to all(eq(:other))
  end

  it 'renders the six forms of a count key' do
    forms = [0, 1, 2, 3, 11, 100].map { |count| I18n.t('trips.trip.day_count', count:, locale: :ar) }

    expect(forms.uniq.size).to eq(6)
    expect(forms[3]).to include('3')
    expect(forms[4]).to include('11')
    expect(forms[5]).to include('100')
  end

  it 'uses the Arabic plural forms in Rails time distances' do
    I18n.with_locale(:ar) do
      expect(ActionController::Base.helpers.distance_of_time_in_words(0, 3.minutes)).to eq('3 دقائق')
      expect(ActionController::Base.helpers.distance_of_time_in_words(0, 2.minutes)).to eq('دقيقتان')
    end
  end
end
