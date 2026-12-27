# frozen_string_literal: true

require 'swagger_helper'

RSpec.describe 'Tracks API', type: :request do
  let(:user) { create(:user) }
  let(:Authorization) { "Bearer #{user.api_key}" }

  geometry_parameter = {
    name: :geometry, in: :query, required: false,
    schema: { type: :string, enum: %w[original display matched compare], default: 'original' },
    description: 'original returns recorded points. display prefers the matched path and falls back to original. ' \
                 'matched returns null geometry when unavailable. compare returns the recorded path and adds ' \
                 'original_geometry and matched_geometry to the feature properties.'
  }
  line = { type: :array, items: { type: :array, items: { type: :number } } }
  geometry = {
    type: :object, nullable: true,
    properties: {
      type: { type: :string, enum: %w[LineString MultiLineString] },
      coordinates: { description: 'A line or array of lines, with positions in [longitude, latitude] order.',
                     oneOf: [line, { type: :array, items: line }] }
    }
  }
  properties = {
    id: { type: :integer, description: 'Track ID' },
    color: { type: :string, description: 'Display color for the track' },
    start_at: { type: :string, description: 'Track start time (ISO 8601)' },
    end_at: { type: :string, description: 'Track end time (ISO 8601)' },
    distance: { type: :number, description: 'Distance in meters' },
    avg_speed: { type: :number, description: 'Average speed in km/h' },
    duration: { type: :number, description: 'Duration in seconds' },
    dominant_mode: { type: :string, nullable: true, description: 'Primary transportation mode' },
    dominant_mode_emoji: { type: :string, nullable: true, description: 'Emoji for transportation mode' },
    map_matching_status: { type: :string, nullable: true },
    map_matching_available: { type: :boolean },
    original_geometry: geometry.merge(description: 'Recorded path in compare mode.'),
    matched_geometry: geometry.merge(description: 'Matched path in compare mode, or null when unavailable.')
  }
  feature = {
    type: :object, properties: {
      type: { type: :string, example: 'Feature' }, geometry: geometry,
      properties: { type: :object, properties: properties }
    }
  }
  collection = {
    type: :object, properties: {
      type: { type: :string, example: 'FeatureCollection' },
      features: { type: :array, items: feature }
    }
  }

  path '/api/v1/tracks' do
    get 'Retrieves tracks as GeoJSON' do
      parameter name: :mask_privacy_zones, in: :query, type: :boolean, required: false,
                description: 'Leave out data inside the user\'s privacy zones'
      parameter geometry_parameter.dup
      tags 'Tracks'
      description 'Returns paginated tracks as a GeoJSON FeatureCollection'
      produces 'application/json'
      security [{ bearer_auth: [] }]
      parameter name: :start_at, in: :query, type: :string, required: false,
                description: 'Start date filter (ISO 8601 format)'
      parameter name: :end_at, in: :query, type: :string, required: false,
                description: 'End date filter (ISO 8601 format)'
      parameter name: :page, in: :query, type: :integer, required: false, description: 'Page number'
      parameter name: :per_page, in: :query, type: :integer, required: false, description: 'Items per page'

      response '200', 'tracks found' do
        schema collection

        let!(:track) { create(:track, user: user) }

        run_test!
      end

      response '401', 'unauthorized' do
        let(:Authorization) { 'Bearer invalid' }

        run_test!
      end
    end
  end

  path '/api/v1/tracks/{id}' do
    parameter name: :id, in: :path, type: :integer, required: true, description: 'Track ID'

    get 'Retrieves a single track as GeoJSON' do
      parameter name: :mask_privacy_zones, in: :query, type: :boolean, required: false,
                description: 'Leave out data inside the user\'s privacy zones'
      parameter geometry_parameter.dup
      tags 'Tracks'
      description 'Returns one GeoJSON track with segment details. Clipped requests return recorded geometry only.'
      produces 'application/json'
      security [{ bearer_auth: [] }]

      response '200', 'track found' do
        schema collection

        let!(:track) { create(:track, user: user) }
        let(:id) { track.id }

        run_test!
      end

      response '404', 'track not found' do
        let(:id) { 999_999 }

        run_test!
      end

      response '401', 'unauthorized' do
        let(:Authorization) { 'Bearer invalid' }
        let(:id) { create(:track).id }

        run_test!
      end
    end
  end
end
