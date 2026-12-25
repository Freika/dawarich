# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Trip tracks keep pauses when another device records later' do
  let(:user) { create(:user, settings: { 'timezone' => 'UTC', 'minutes_between_routes' => 30 }) }

  # Synthetic coordinates in the open ocean; no imported photos or real recordings.
  def recorded_track(tracker_id, times, longitudes)
    track = create(:track, user:, tracker_id:, start_at: times.first, end_at: times.last,
                           original_path: "LINESTRING(#{longitudes.map { |lon| "#{lon} -40" }.join(', ')})")
    times.zip(longitudes).each do |time, longitude|
      create(:point, user:, track:, tracker_id:, timestamp: time.to_i, lonlat: "POINT(#{longitude} -40)")
    end
    track
  end

  it 'draws the complete map track across a long pause when no device points were removed' do
    times = [Time.utc(2026, 1, 1, 8), Time.utc(2026, 1, 1, 8, 10),
             Time.utc(2026, 1, 1, 11), Time.utc(2026, 1, 1, 11, 10)]
    longitudes = [-140.0, -140.01, -140.02, -140.03]
    phone = recorded_track('synthetic-phone', times, longitudes)
    recorded_track('synthetic-watch', [Time.utc(2026, 1, 1, 12), Time.utc(2026, 1, 1, 12, 10)],
                   [-140.04, -140.05])
    trip = create(:trip, user:, started_at: Time.utc(2026, 1, 1, 7), ended_at: Time.utc(2026, 1, 1, 13),
                         path: nil, skip_calculation_enqueue: true)

    expect(trip.multiple_recording_devices?).to be(true)
    expect(trip.primary_device_points.where(track_id: phone.id).pluck(:id))
      .to match_array(phone.points.pluck(:id))

    # This tile contains every synthetic coordinate, away from its edges.
    map_rows = Tracks::VectorTileQuery.new(
      scope: user.scoped_tracks, z: 10, x: 113, y: 636,
      privacy_zone_masker: Maps::PrivacyZoneMasker.none,
      clip_points_scope: user.points, clip_start_at: trip.started_at, clip_end_at: trip.ended_at
    ).feature_rows.select { |row| row['id'].to_i == phone.id }
    expect(map_rows.size).to eq(1)
    map_parts = ActiveRecord::Base.connection.select_value(
      Track.sanitize_sql_array(['SELECT ST_NumGeometries(?::geometry)', map_rows.first['geom']])
    )
    expect(map_parts).to eq(1)

    trip_rows = Trips::RoutesTileQuery.new(
      trip:, z: 10, x: 113, y: 636, timezone: 'UTC', points_scope: trip.primary_device_points
    ).feature_rows.select { |row| row['track_id'].to_i == phone.id }

    expect(trip_rows.size).to eq(1)
    expect(JSON.parse(trip_rows.first['geojson'])).to eq(
      'type' => 'LineString', 'coordinates' => longitudes.map { |lon| [lon, -40.0] }
    )
  end
end
