# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Continuous slow movement remains visible in tracks', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  it 'keeps the moving points between two faster stretches in the map track geometry' do
    user = create(:user, settings: {
                    'timezone' => 'UTC',
                    'minutes_between_routes' => 30,
                    'visit_min_duration_minutes' => 5,
                    'visit_radius_meters' => 100
                  })
    start_at = Time.utc(2025, 2, 10, 10)

    # Made-up coordinates in the South Pacific. Reports arrive every minute.
    # Move about 170 m/min, then 15 m/min for 20 minutes, then 170 m/min again.
    # Every point moves east; there is no stop, recording gap or anomaly.
    longitudes = (0..5).map { |step| -140.0 + step * 0.002 }
    longitudes += (1..20).map { |step| longitudes.last + step * 0.00018 }
    departure_lon = longitudes.last
    longitudes += (1..5).map { |step| departure_lon + step * 0.002 }

    points = longitudes.each_with_index.map do |longitude, minute|
      create(:point, user: user, tracker_id: 'synthetic-slow-movement', anomaly: false,
                     timestamp: (start_at + minute.minutes).to_i,
                     lonlat: "POINT(#{longitude} -40.0)", accuracy: 1,
                     velocity: minute.between?(6, 25) ? 0.256 : 2.84)
    end

    travel_to(start_at + 1.hour) do
      session = Tracks::SessionManager.create_for_user(user.id)
      begin
        chunk = {
          chunk_id: 'synthetic-slow-movement',
          start_timestamp: points.first.timestamp, end_timestamp: points.last.timestamp,
          buffer_start_timestamp: points.first.timestamp, buffer_end_timestamp: points.last.timestamp
        }
        Tracks::TimeChunkProcessorJob.perform_now(user.id, session.session_id, chunk)
      ensure
        session.cleanup_session
      end

      expect(user.points.not_anomaly.count).to eq(31)
      expect(user.tracks.count).to be_positive

      get api_v1_tracks_url, headers: { 'Authorization' => "Bearer #{user.api_key}" },
                             params: { start_at: start_at.iso8601, end_at: (start_at + 1.hour).iso8601 }

      expect(response).to have_http_status(:ok)
      coordinates = response.parsed_body.fetch('features').flat_map do |feature|
        feature.fetch('geometry').fetch('coordinates')
      end
      middle = points[15]
      expect(coordinates).to include([middle.lonlat.x, middle.lonlat.y]),
                             'A valid moving point disappears from track geometry despite minute-by-minute recording'
      expect(points.map { |point| point.reload.track_id }).to all(be_present)
    end
  end
end
