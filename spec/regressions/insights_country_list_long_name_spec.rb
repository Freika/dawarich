# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Insights country list with a long country name', type: :request do
  let(:user) { create(:user, settings: { 'timezone' => 'Etc/UTC' }) }
  let(:long_country_name) { 'Synthetic Archipelago With A Very Long Country Name' }

  before do
    create(:stat, user:, year: 2025, month: 1, distance: 1_000,
                  daily_distance: { '1' => 1_000 }, toponyms: [])

    # Made-up ocean coordinates and country label; enough days to cross the 183-day threshold.
    Residency::DayCounter::THRESHOLD_DAYS.times do |day|
      create(:point, user:, country_name: long_country_name, lonlat: 'POINT(-140 -50)',
                     timestamp: Time.utc(2025, 1, 1, 12).to_i + day.days.to_i)
    end

    sign_in user
  end

  it 'truncates only the name, keeping the threshold warning and day count visible' do
    get map_residency_path(year: 2025)

    expect(response).to have_http_status(:ok)
    row = Nokogiri::HTML(response.body)
                  .at_css(%([data-testid="year-calendar-countries"] button[data-country="#{long_country_name}"]))
    expect(row).to be_present

    name = row.at_css('.truncate')
    expect(name.text.strip).to eq(long_country_name)
    expect(name['title']).to eq(long_country_name)
    expect(name.at_css('svg')).to be_nil
    expect(row.at_css('svg')).to be_present
    expect(row.css('span').last.text.strip).to eq(Residency::DayCounter::THRESHOLD_DAYS.to_s)
  end
end
