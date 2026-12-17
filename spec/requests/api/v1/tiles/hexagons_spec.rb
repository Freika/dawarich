# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'H3 vector tiles', type: :request do
  let(:user) { create(:user) }
  let(:time) { 1.day.ago.to_i }
  let(:params) { { api_key: user.api_key, start_at: time - 60, end_at: time + 60 } }
  let(:path) { '/api/v1/tiles/hexagons/0/0/0.mvt' }

  def point_at(lon, lat, **attributes)
    create(:point, user:, longitude: lon, latitude: lat, lonlat: "POINT(#{lon} #{lat})",
                   timestamp: time, **attributes)
  end

  it 'returns H3 strings, density and counts, without individual point data' do
    point_at(0, 0)
    get path, params: params.except(:api_key), headers: { 'Authorization' => "Bearer #{user.api_key}" }

    expect(response.media_type).to eq('application/vnd.mapbox-vector-tile')
    expect(response.body.b).to include('hexagons', 'h3_index', 'log_count', 'count',
                                       H3.from_geo_coordinates([0, 0], 3).to_s(16))
    expect(response.body.b).not_to include('timestamp', 'longitude', 'latitude')
    expect(response.headers['Cache-Control']).to include('private')
    expect(response.headers['Vary']).to include('Authorization')
  end

  it 'keeps one complete cell on both sides of the prime meridian, including across fetch batches' do
    stub_const('Points::HexagonTileQuery::FETCH_SIZE', 1)
    point_at(-0.001, 0.01)
    point_at(0.001, 0.01)
    cell = H3.from_geo_coordinates([0.01, -0.001], 6).to_s(16)
    expect(H3.from_geo_coordinates([0.01, 0.001], 6).to_s(16)).to eq(cell)

    [127, 128].each do |column|
      get "/api/v1/tiles/hexagons/8/#{column}/127.mvt", params: params
      expect(response.body.b).to include(cell, [Math.log10(2)].pack('E'))
    end
  end

  it 'clips a date-line cell to both world edges without drawing it over Greenwich' do
    point_at(179.99999, 0.001)
    [0, 255].each do |column|
      get "/api/v1/tiles/hexagons/8/#{column}/127.mvt", params: params
      expect(response).to have_http_status(:ok)
    end
    get '/api/v1/tiles/hexagons/8/128/127.mvt', params: params
    expect(response).to have_http_status(:no_content)
  end

  it 'excludes other accounts, anomalies, other imports and dates' do
    file = create(:import, user:)
    point_at(3, 5, user: create(:user))
    point_at(2, 4, anomaly: true, import: file)
    point_at(4, 6, timestamp: time - 120, import: file)
    point_at(5, 7, import: create(:import, user:))
    get path, params: params.merge(import_id: file.id)
    expect(response).to have_http_status(:no_content)
  end

  it 'masks privacy zones before counting, even without an explicit mask parameter' do
    tag = create(:tag, :privacy_zone, user:, privacy_radius_meters: 100)
    place = create(:place, user:, latitude: 52.444, longitude: 13.41, lonlat: 'POINT(13.41 52.444)')
    create(:tagging, tag:, taggable: place)
    point_at(13.41, 52.444)
    get path, params: params
    expect(response).to have_http_status(:no_content)
  end

  it 'refreshes conditional responses after a point changes' do
    point_at(0, 0)
    get path, params: params
    headers = { 'If-None-Match' => response.headers.fetch('ETag') }
    get(path, params:, headers:)
    expect(response).to have_http_status(:not_modified)
    point_at(12, 14)
    get(path, params:, headers:)
    expect(response).to have_http_status(:ok)
  end

  it 'applies the Cloud Lite window before aggregation' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    user.update_column(:plan, User.plans[:lite])
    point_at(10, 10, timestamp: (DawarichSettings::LITE_DATA_WINDOW + 1.day).ago.to_i)
    get path, params: { api_key: user.api_key }
    expect(response).to have_http_status(:no_content)
  end

  it 'counts repeated observations beyond the former browser limit without returning raw rows' do
    Point.connection.execute(<<~SQL)
      INSERT INTO points (user_id, timestamp, lonlat, created_at, updated_at)
      SELECT #{user.id}, #{time} - i, ST_SetSRID(ST_MakePoint(10, 10), 4326), NOW(), NOW()
      FROM generate_series(1, 100001) AS i
    SQL
    get path, params: params.merge(start_at: time - 100_002)
    expect(response).to have_http_status(:ok)
    expect(response.body.b).to include([Math.log10(100_001)].pack('E'))
    expect(response.body.bytesize).to be < 1024
  end

  it 'returns an uncached error instead of partial counts when successive batches exhaust the budget' do
    point_at(1, 1)
    point_at(2, 2)
    stub_const('Points::HexagonTileQuery::FETCH_SIZE', 1)
    allow(Points::HexagonTileQuery).to receive(:new).and_wrap_original do |factory, **args|
      factory.call(**args).tap do |query|
        allow(query).to receive(:monotonic_ms).and_return(0, 1, VectorTileTimeout.query_timeout_ms + 1)
      end
    end

    get path, params: params
    expect(response).to have_http_status(:service_unavailable)
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.headers['ETag']).to be_nil
  end

  it 'requires authentication, valid coordinates and a complete range' do
    get path
    expect(response).to have_http_status(:unauthorized)
    get '/api/v1/tiles/hexagons/1/2/0.mvt', params: params
    expect(response).to have_http_status(:bad_request)
    get path, params: params.except(:end_at)
    expect(response).to have_http_status(:bad_request)
  end
end
