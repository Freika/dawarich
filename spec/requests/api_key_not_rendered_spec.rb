# frozen_string_literal: true

require 'rails_helper'

# The web app calls /api/v1 with the sign-in session, so pages must not carry
# the user's API key: anything in the HTML is one XSS, browser extension or
# screen share away from a credential that never expires.
RSpec.describe 'API key stays out of app pages', type: :request do
  let(:user) { create(:user) }
  let(:trip) { create(:trip, user:, path: 'LINESTRING(13.4 52.5, 13.45 52.52)') }

  before do
    sign_in user
    create(:stat, user:, year: 2024, month: 6)
  end

  {
    'map' => -> { map_path },
    'trips index' => -> { trips_path },
    'trip' => -> { trip_path(trip) },
    'trip form' => -> { edit_trip_path(trip) },
    'new trip' => -> { new_trip_path },
    'monthly stats' => -> { month_stats_path(year: 2024, month: 6) }
  }.each do |page, path|
    it "renders the #{page} page without the API key" do
      trip
      get instance_exec(&path)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(user.api_key)
    end
  end

  # The onboarding modal is on every page; its QR code encodes the key for the
  # mobile app, so it is fetched only once that step is on screen.
  it 'loads the onboarding QR code only when it is shown' do
    payload = { 'server_url' => 'http://www.example.com/', 'api_key' => user.api_key }.to_json
    qr_code = ResponsiveQrSvg.call(payload, size: 3)

    get map_path
    frame = Nokogiri::HTML(response.body).at_css('turbo-frame#onboarding-api-key-qr')

    expect(response.body).not_to include(qr_code)
    expect(frame['loading']).to eq('lazy')

    get frame['src']

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(qr_code)
    expect(response.headers['Cache-Control']).to include('no-store')
  end

  it 'gives the map its per-user cache scope instead' do
    get map_path

    map = Nokogiri::HTML(response.body).at_css("[data-controller~='maps--maplibre']")
    expect(map['data-maps--maplibre-cache-scope-value']).to eq(user.client_cache_scope)
  end

  it 'scopes trip tile URLs to the user for the browser cache' do
    get trip_path(trip)

    map = Nokogiri::HTML(response.body).at_css("[data-controller~='trip-maplibre']")
    expect(map['data-trip-maplibre-tiles-url-value']).to include("u=#{user.client_cache_scope}")
  end

  it 'gives trip cards their per-user cache scope' do
    trip
    get trips_path

    card = Nokogiri::HTML(response.body).at_css("#trip-#{trip.id} [data-controller='trip-maplibre-preview']")
    expect(card['data-trip-maplibre-preview-cache-scope-value']).to eq(user.client_cache_scope)
  end

  # Views that show the key on purpose, for setting up external clients: the
  # account page (OwnTracks, Overland, the mobile app) and the admin user page.
  it 'renders the key only on the pages that hand it to external clients' do
    allowed = %w[
      app/views/devise/registrations/_api_key.html.erb
      app/views/settings/users/show.html.erb
    ]
    offenders = Rails.root.glob('app/views/**/*.erb').filter_map do |file|
      relative = file.relative_path_from(Rails.root).to_s
      relative if File.read(file).match?(/user\.api_key\b/) && allowed.exclude?(relative)
    end

    expect(offenders).to be_empty
  end
end
