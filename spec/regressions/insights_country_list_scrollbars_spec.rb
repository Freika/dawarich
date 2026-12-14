# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Insights country list scrollbars', type: :request do
  let(:user) { create(:user, :pro_plan, settings: { 'timezone' => 'Etc/UTC' }) }
  let(:long_country_name) { 'Synthetic Archipelago With A Very Long Country Name' }

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

    create(:stat, user:, year: 2025, month: 1, distance: 1_000,
                  daily_distance: { '1' => 1_000 }, toponyms: [])

    # Made-up ocean coordinates and country labels; no geocoding is needed.
    295.times do |day|
      create(:point, user:, country_name: long_country_name,
                     timestamp: Time.utc(2025, 1, 1, 12).to_i + day.days.to_i,
                     lonlat: 'POINT(-140 -50)', reverse_geocoded_at: Time.current)
    end
    11.times do |index|
      create(:point, user:, country_name: "Synthetic Country #{index}",
                     timestamp: Time.utc(2025, 11, index + 1, 12).to_i,
                     lonlat: 'POINT(-140.001 -50.001)', reverse_geocoded_at: Time.current)
    end

    sign_in user
  end

  it 'requests a thin vertical scrollbar and prevents horizontal scrolling beside the calendar' do
    get insights_path(year: 2025)

    expect(response).to have_http_status(:ok)
    frame = Nokogiri::HTML(response.body).at_css('turbo-frame#residency-content')
    expect(frame&.[]('src')).to eq(map_residency_path(year: 2025))

    get map_residency_path(year: 2025)

    expect(response).to have_http_status(:ok)
    countries = Nokogiri::HTML(response.body).at_css('[data-testid="year-calendar-countries"]')
    expect(countries).to be_present
    expect(countries.css('button').size).to eq(12)
    leading_country = countries.at_css('button')
    expect(leading_country['data-country']).to eq(long_country_name)
    expect(leading_country.css('span').last.text.strip).to eq('295')

    # Check the scroll policy delivered by the real Insights frame response.
    aggregate_failures 'country list scroll policy' do
      expect(countries['class'].split).to include('overflow-y-auto')
      expect(countries['class'].split).to include('overflow-x-hidden')
      expect(countries['class'].split).to include('[scrollbar-width:thin]')
      # A single shrinkable column keeps a long name from widening the rows past the list.
      expect(countries['class'].split).to include('grid-cols-1')
    end

    # The tax-threshold warning stays visible when a long name is cut short with an ellipsis.
    expect(leading_country.at_css('svg')).to be_present
    expect(leading_country.at_css('.truncate svg')).to be_nil
  end
end
