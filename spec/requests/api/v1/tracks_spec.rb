# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/api/v1/tracks', type: :request do
  let(:user) { create(:user) }
  let(:headers) { { 'Authorization' => "Bearer #{user.api_key}" } }

  describe 'GET /index' do
    let!(:track1) do
      create(:track, user: user,
             start_at: Time.zone.parse('2024-01-01 10:00'),
             end_at: Time.zone.parse('2024-01-01 12:00'))
    end
    let!(:track2) do
      create(:track, user: user,
             start_at: Time.zone.parse('2024-01-02 10:00'),
             end_at: Time.zone.parse('2024-01-02 12:00'))
    end
    let!(:other_user_track) { create(:track) } # Different user

    it 'returns successful response' do
      get api_v1_tracks_url, headers: headers
      expect(response).to be_successful
    end

    it 'returns GeoJSON FeatureCollection format' do
      get api_v1_tracks_url, headers: headers
      json = JSON.parse(response.body)

      expect(json['type']).to eq('FeatureCollection')
      expect(json['features']).to be_an(Array)
    end

    it 'returns only current user tracks' do
      get api_v1_tracks_url, headers: headers
      json = JSON.parse(response.body)

      expect(json['features'].length).to eq(2)
      track_ids = json['features'].map { |f| f['properties']['id'] }
      expect(track_ids).to contain_exactly(track1.id, track2.id)
      expect(track_ids).not_to include(other_user_track.id)
    end

    it 'includes default color in feature properties' do
      get api_v1_tracks_url, headers: headers
      json = JSON.parse(response.body)

      json['features'].each do |feature|
        expect(feature['properties']['color']).to eq('#6366F1')
      end
    end

    it 'includes GeoJSON geometry' do
      get api_v1_tracks_url, headers: headers
      json = JSON.parse(response.body)

      json['features'].each do |feature|
        expect(feature['geometry']).to be_present
        expect(feature['geometry']['type']).to eq('LineString')
        expect(feature['geometry']['coordinates']).to be_an(Array)
      end
    end

    it 'includes track metadata in properties' do
      get api_v1_tracks_url, headers: headers
      json = JSON.parse(response.body)

      feature = json['features'].first
      expect(feature['properties']).to include(
        'id', 'color', 'start_at', 'end_at', 'distance', 'avg_speed', 'duration'
      )
    end

    it 'sets pagination headers' do
      get api_v1_tracks_url, headers: headers

      expect(response.headers['X-Current-Page']).to be_present
      expect(response.headers['X-Total-Pages']).to be_present
      expect(response.headers['X-Total-Count']).to be_present
    end

    context 'with pagination parameters' do
      before do
        create_list(:track, 5, user: user)
      end

      it 'respects per_page parameter' do
        get api_v1_tracks_url, params: { per_page: 2 }, headers: headers
        json = JSON.parse(response.body)

        expect(json['features'].length).to eq(2)
        expect(response.headers['X-Total-Pages'].to_i).to be > 1
      end

      it 'respects page parameter' do
        get api_v1_tracks_url, params: { page: 2, per_page: 2 }, headers: headers

        expect(response.headers['X-Current-Page']).to eq('2')
      end
    end

    context 'with date range filtering' do
      it 'returns tracks that overlap with date range' do
        get api_v1_tracks_url, params: {
          start_at: '2024-01-01T00:00:00',
          end_at: '2024-01-01T23:59:59'
        }, headers: headers

        json = JSON.parse(response.body)
        expect(json['features'].length).to eq(1)
        expect(json['features'].first['properties']['id']).to eq(track1.id)
      end

      it 'includes tracks that start before and end after range' do
        long_track = create(:track, user: user,
                            start_at: Time.zone.parse('2024-01-01 08:00'),
                            end_at: Time.zone.parse('2024-01-03 20:00'))

        get api_v1_tracks_url, params: {
          start_at: '2024-01-02T00:00:00',
          end_at: '2024-01-02T23:59:59'
        }, headers: headers

        json = JSON.parse(response.body)
        track_ids = json['features'].map { |f| f['properties']['id'] }
        expect(track_ids).to include(long_track.id, track2.id)
      end

      it 'excludes tracks outside date range' do
        get api_v1_tracks_url, params: {
          start_at: '2024-01-05T00:00:00',
          end_at: '2024-01-05T23:59:59'
        }, headers: headers

        json = JSON.parse(response.body)
        expect(json['features']).to be_empty
      end
    end

    context 'without authentication' do
      it 'returns unauthorized' do
        get api_v1_tracks_url
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context 'when user has no tracks' do
      let(:user_without_tracks) { create(:user) }

      it 'returns empty FeatureCollection' do
        get api_v1_tracks_url, headers: { 'Authorization' => "Bearer #{user_without_tracks.api_key}" }
        json = JSON.parse(response.body)

        expect(json['type']).to eq('FeatureCollection')
        expect(json['features']).to eq([])
      end
    end
  end

  describe 'GET /show' do
    let!(:track) do
      create(:track, user: user,
             start_at: Time.zone.parse('2024-01-01 10:00'),
             end_at: Time.zone.parse('2024-01-01 11:00'),
             distance: 5000.0,
             avg_speed: 30.5,
             duration: 3600)
    end
    let!(:segment1) do
      create(:track_segment, :walking, track: track,
             start_index: 0, end_index: 5, distance: 2000, duration: 1800)
    end
    let!(:segment2) do
      create(:track_segment, track: track,
             start_index: 6, end_index: 10, distance: 3000, duration: 1800)
    end

    it 'returns successful response with GeoJSON FeatureCollection' do
      get api_v1_track_url(track), headers: headers
      expect(response).to be_successful

      json = JSON.parse(response.body)
      expect(json['type']).to eq('FeatureCollection')
      expect(json['features'].length).to eq(1)
    end

    it 'returns track properties' do
      get api_v1_track_url(track), headers: headers
      json = JSON.parse(response.body)

      properties = json['features'].first['properties']
      expect(properties['id']).to eq(track.id)
      expect(properties['color']).to eq('#6366F1')
      expect(properties['start_at']).to eq(track.start_at.utc.iso8601)
      expect(properties['end_at']).to eq(track.end_at.utc.iso8601)
      expect(properties['distance']).to eq(5000)
      expect(properties['avg_speed']).to eq(30.5)
      expect(properties['duration']).to eq(3600)
    end

    it 'limits a mixed Track detail to consecutive Points in the selected import' do
      selected_import = create(:import, user:)
      other_import = create(:import, user:)
      [[0.001, selected_import], [0.002, selected_import], [0.003, other_import],
       [0.004, selected_import], [0.005, selected_import]].each_with_index do |(longitude, point_import), index|
        create(:point, user:, track:, import: point_import, longitude:, latitude: 0.001,
                       timestamp: track.start_at.to_i + (index * 10))
      end

      get api_v1_track_url(track), headers:, params: { import_id: selected_import.id, geometry: 'compare' }

      expect(response).to have_http_status(:ok)
      feature = JSON.parse(response.body).fetch('features').first
      expect(feature.dig('geometry', 'type')).to eq('MultiLineString')
      expect(feature.dig('geometry', 'coordinates')).to eq(
        [[[0.001, 0.001], [0.002, 0.001]], [[0.004, 0.001], [0.005, 0.001]]]
      )
      expect(feature.dig('properties', 'segments')).to eq([])
      expect(feature.dig('properties', 'distance')).to be < 5000
      expect(feature.dig('properties', 'duration')).to eq(40)
      expect(feature['properties']).to include('map_matching_available' => false)
      expect(feature['properties'].keys).not_to include('original_geometry', 'matched_geometry')
    end

    it 'clips a Track crossing the requested range to its Points inside that range' do
      crossing = create(:track, user:, start_at: Time.utc(2024, 1, 1, 23, 50),
                                end_at: Time.utc(2024, 1, 2, 0, 20))
      create(:track_segment, :walking, track: crossing, start_index: 0, end_index: 2)
      [[0.001, Time.utc(2024, 1, 1, 23, 50)], [0.002, Time.utc(2024, 1, 2, 0, 5)],
       [0.003, Time.utc(2024, 1, 2, 0, 20)]].each do |longitude, time|
        create(:point, user:, track: crossing, longitude:, latitude: 0.001, timestamp: time.to_i)
      end

      get api_v1_track_url(crossing), headers:,
                                      params: { geometry: 'compare', start_at: '2024-01-02T00:00:00Z',
                                                end_at: '2024-01-02T23:59:59Z' }

      expect(response).to have_http_status(:ok)
      feature = JSON.parse(response.body).fetch('features').first
      expect(feature.dig('geometry', 'coordinates')).to eq([[0.002, 0.001], [0.003, 0.001]])
      expect(feature.dig('properties', 'start_at')).to eq('2024-01-02T00:05:00Z')
      expect(feature.dig('properties', 'duration')).to eq(900)
      expect(feature['properties']).to include('map_matching_available' => false)
      expect(feature['properties'].keys).not_to include('original_geometry', 'matched_geometry')
      expect(feature.dig('properties', 'segments')).to eq([])
    end

    it 'does not fall back to the full path if only one linked point is inside the window' do
      create(:point, user:, track:, timestamp: track.start_at.to_i)
      create(:point, user:, track:, timestamp: track.end_at.to_i)

      get api_v1_track_url(track), headers:, params: { geometry: 'compare', start_at: '2024-01-01T10:30:00Z',
                                                      end_at: '2024-01-01T23:59:59Z' }
      expect(response).to have_http_status(:not_found)
    end

    it 'returns the whole Track when it lies inside the requested range' do
      [0.001, 0.002].each_with_index do |longitude, index|
        create(:point, user:, track:, longitude:, latitude: 0.001, timestamp: track.start_at.to_i + (index * 60))
      end

      get api_v1_track_url(track), headers:,
                                   params: { start_at: '2024-01-01T00:00:00Z', end_at: '2024-01-01T23:59:59Z' }

      properties = JSON.parse(response.body).dig('features', 0, 'properties')
      expect(properties['distance']).to eq(5000)
      expect(properties['segments'].length).to eq(2)
    end

    it 'returns the whole Track crossing the requested range when none of its Points are linked' do
      get api_v1_track_url(track), headers:,
                                   params: { start_at: '2024-01-01T10:30:00Z', end_at: '2024-01-01T23:59:59Z' }

      properties = JSON.parse(response.body).dig('features', 0, 'properties')
      expect(properties['distance']).to eq(5000)
      expect(properties['segments'].length).to eq(2)
    end

    it 'includes segments with transportation mode data' do
      get api_v1_track_url(track), headers: headers
      json = JSON.parse(response.body)

      segments = json['features'].first['properties']['segments']
      expect(segments.length).to eq(2)

      first_segment = segments.first
      expect(first_segment['mode']).to eq('walking')
      expect(first_segment['emoji']).to be_present
      expect(first_segment['color']).to be_present
      expect(first_segment['start_index']).to eq(0)
      expect(first_segment['end_index']).to eq(5)
    end

    it 'keeps original geometry by default and supports explicit display and compare variants' do
      track.update!(
        matched_path: 'MULTILINESTRING((-74.006 40.7128, -74.0065 40.7129, -74.007 40.713))',
        map_matching_status: :matched,
        map_matching_input_digest: 'current'
      )
      allow(DawarichSettings).to receive(:map_matching_enabled?).and_return(true)
      allow(Flipper).to receive(:enabled?).with(:map_matching_shadow_mode).and_return(false)

      get api_v1_track_url(track), headers: headers
      expect(JSON.parse(response.body).dig('features', 0, 'geometry', 'type')).to eq('LineString')

      get api_v1_track_url(track), headers: headers, params: { geometry: 'display' }
      feature = JSON.parse(response.body).dig('features', 0)
      expect(feature.dig('geometry', 'type')).to eq('MultiLineString')
      expect(feature.dig('properties', 'map_matching_status')).to eq('matched')

      get api_v1_track_url(track), headers: headers, params: { geometry: 'compare' }
      properties = JSON.parse(response.body).dig('features', 0, 'properties')
      expect(properties.dig('original_geometry', 'type')).to eq('LineString')
      expect(properties.dig('matched_geometry', 'type')).to eq('MultiLineString')
    end

    it 'returns not found for another user track' do
      other_user = create(:user)
      other_track = create(:track, user: other_user)

      get api_v1_track_url(other_track), headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it 'returns not found for non-existent track' do
      get api_v1_track_url(id: -1), headers: headers
      expect(response).to have_http_status(:not_found)
    end

    context 'without authentication' do
      it 'returns unauthorized' do
        get api_v1_track_url(track)
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end
end
