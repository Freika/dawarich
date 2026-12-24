# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Place visit links to the map', type: :request do
  let(:user) { create(:user, settings: { 'timezone' => 'America/Los_Angeles' }) }
  let(:place) { create(:place, user:) }

  before do
    sign_in user
    start = Time.utc(2026, 10, 17, 6, 40)
    create(:visit, user:, place:, started_at: start, ended_at: start + 1.hour)
  end

  it 'opens the displayed start day outside the drawer even for an overnight visit' do
    get place_path(place)

    expect_visit_link
  end

  it 'links to the same day when opened inside the map panel' do
    get place_path(place, map_panel: true), headers: { 'Turbo-Frame' => 'place-drawer' }

    expect_visit_link
  end

  def expect_visit_link
    expect(response).to have_http_status(:ok)
    link = Nokogiri::HTML(response.body).at_css('.place-drawer__visit a')
    expect(link).to be_present
    expect(link['data-turbo-frame']).to eq('_top')
    expect(link['href']).to eq(map_v2_path(date: '2026-10-16'))
    expect(link.at_css('time').text).to eq(I18n.l(Date.new(2026, 10, 16), format: :medium))
  end
end
