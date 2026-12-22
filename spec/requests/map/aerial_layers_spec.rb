# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Aerial map settings', type: :request do
  before { sign_in create(:user) }

  def settings_page(external_layers:)
    allow(DawarichSettings).to receive(:external_map_layers?).and_return(external_layers)
    get map_v2_path
    Nokogiri::HTML(response.body)
  end

  it 'offers imagery only under map style and explains external requests' do
    page = settings_page(external_layers: true)

    expect(page.css('#map-style option').map { _1['value'] }).to include('satellite', 'aerial_world')
    expect(page.css('#map-3d-view option').map { _1['value'] }).to eq(%w[off buildings terrain])
    expect(page.at_css('#map-imagery-privacy')).to be_present
  end

  it 'keeps buildings available when external layers are disabled' do
    page = settings_page(external_layers: false)

    expect(page.css('#map-style option').map { _1['value'] }).not_to include('satellite')
    expect(page.css('#map-style option').map { _1['value'] }).not_to include('aerial_world')
    expect(page.css('#map-3d-view option').map { _1['value'] }).to eq(%w[off buildings])
    expect(page.at_css('#map-imagery-privacy')).to be_nil
  end
end
