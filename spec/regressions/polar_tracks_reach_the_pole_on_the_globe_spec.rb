# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Polar tracks on the globe', type: :request do
  let(:user) { create(:user) }
  let(:start) { Time.utc(2026, 3, 10, 10) }
  let(:world) { '/api/v1/tiles/tracks/0/0/0.mvt' }
  let(:params) { { api_key: user.api_key, polar: 'true', start_at: start.iso8601, end_at: (start + 2.hours).iso8601 } }

  def flight(latitude)
    create(:track, user:, tracker_id: latitude.to_s, start_at: start, end_at: start + 1.hour, dominant_mode: :flying,
                   original_path: "LINESTRING(-120 #{latitude}, 64 #{latitude})")
  end

  def rows(masker: Maps::PrivacyZoneMasker.new(user))
    Tracks::PolarTileQuery.new(scope: user.tracks, z: 0, x: 0, y: 0,
                               privacy_zone_masker: masker).feature_rows
  end

  it 'retains both polar arcs beyond the coordinate limit of a zoom 3 tile' do
    north = flight(83)
    south = flight(-83)
    extent = Tracks::VectorTileQuery::EXTENT
    bounds = rows.to_h do |row|
      sql = Track.sanitize_sql_array(['SELECT ST_YMin(g), ST_YMax(g) FROM (SELECT ?::geometry AS g) AS tile',
                                      row.fetch('geom')])
      [row.fetch('id'), Track.connection.select_rows(sql).first.map(&:to_f)]
    end

    expect(bounds.fetch(north.id).last).to be_within(1).of(0)
    expect(bounds.fetch(south.id).first).to be_within(1).of(extent)
    [bounds.fetch(north.id).first, extent - bounds.fetch(south.id).last].each do |offset|
      latitude = Math.atan(Math.sinh(Math::PI * (1 - (2 * offset / extent)))) * 180 / Math::PI
      expect(latitude).to be_within(0.1).of(89.75)
    end
  end

  it 'leaves ordinary tracks out and keeps the response distinct from the normal world tile' do
    create(:track, user:, start_at: start, end_at: start + 1.hour, original_path: 'LINESTRING(12 40, 13 42)')
    get world, params: params.except(:polar)
    expect(response).to have_http_status(:ok)
    etag = response.headers.fetch('ETag')

    get world, params:, headers: { 'If-None-Match' => etag }
    expect(response).to have_http_status(:no_content)
  end

  it 'uses the displayed path on the globe and invalidates the polar tile when matching changes' do
    create(:track, user:, start_at: start, end_at: start + 1.hour,
                   original_path: 'LINESTRING(10 86, 11 86)', matched_path: 'MULTILINESTRING((10 84, 11 84))',
                   map_matching_status: :matched, map_matching_input_digest: 'current')
    allow(Tracks::DisplayPath).to receive(:enabled?).and_return(false)
    get(world, params:)
    expect(response).to have_http_status(:ok)
    etag = response.headers.fetch('ETag')

    allow(Tracks::DisplayPath).to receive(:enabled?).and_return(true)
    get world, params:, headers: { 'If-None-Match' => etag }
    expect(response).to have_http_status(:no_content)

    get world, params: params.merge(speed_coloring: 'true')
    expect(response).to have_http_status(:ok)
  end

  it 'limits the extra tile to the account, date range and chosen import' do
    track = flight(83)
    get world, params: params.merge(speed_coloring: 'true')
    expect(response).to have_http_status(:ok)
    expect(response.body.b).to include('flying')

    get world, params: params.merge(api_key: create(:user).api_key)
    expect(response).to have_http_status(:no_content)
    get world, params: params.merge(start_at: (start + 1.day).iso8601, end_at: (start + 2.days).iso8601)
    expect(response).to have_http_status(:no_content)
    get world, params: params.merge(import_id: create(:import, user:).id)
    expect(response).to have_http_status(:no_content)

    create(:point, user:, track:, timestamp: start.to_i + 60, lonlat: 'POINT(-120 83)')
    get world, params: params.merge(end_at: (start + 5.minutes).iso8601)
    expect(response).to have_http_status(:no_content)
  end

  it 'only serves the supplemental tile at world zoom' do
    get('/api/v1/tiles/tracks/1/0/0.mvt', params:)
    expect(response).to have_http_status(:bad_request)
  end

  [
    [10, 89, 'LINESTRING(10 89, 10 89.002)'],
    [0, 89.9, 'LINESTRING(1 89.9, 1 89.901)'],
    [179.99, -89, 'LINESTRING(-179.99 -89, -179.99 -89.001)'],
    [0, 89.999, 'LINESTRING(170 89.999, 170 89.998)']
  ].each do |lon, lat, path|
    it "masks a private stay near #{lon}, #{lat} beyond the Mercator grid" do
      tag = create(:tag, :privacy_zone, user:, privacy_radius_meters: 500)
      place = create(:place, user:, latitude: lat, longitude: lon, lonlat: "POINT(#{lon} #{lat})")
      create(:tagging, tag:, taggable: place)
      create(:track, user:, start_at: start, end_at: start + 1.hour, original_path: path)
      expect(rows(masker: Maps::PrivacyZoneMasker.none)).not_to be_empty
      get(world, params:)
      expect(response).to have_http_status(:no_content)
    end
  end

  it 'keeps the public parts of an arc without bridging a private crossing' do
    circle = Maps::PrivacyZoneMasker::Circle.new(lon: 0, lat: 89.9, radius: 500)
    masker = Maps::PrivacyZoneMasker.new(user, circles: [circle])
    create(:track, user:, start_at: start, end_at: start + 1.hour,
                   original_path: 'LINESTRING(1 89.88, 1 89.89, 1 89.91, 1 89.92)')
    geometry = rows(masker:).sole.fetch('geom')
    sql = Track.sanitize_sql_array(['SELECT ST_NumGeometries(?::geometry)', geometry])
    expect(Track.connection.select_value(sql)).to eq(2)
  end
end
