# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Continuous walking in a compact area keeps all track points' do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) do
    create(:user, settings: { 'timezone' => 'UTC', 'minutes_between_routes' => 60,
                              'visit_min_duration_minutes' => 5, 'visit_radius_meters' => 100 })
  end
  let(:start_timestamp) { Time.utc(2026, 11, 15, 12).to_i }
  let(:points) do
    # Made-up coordinates in the South Pacific. Every step is 30 m in 30 s:
    # five minutes approaching, twelve minutes walking around a 60 m square,
    # then five minutes leaving. There are no pauses or recording gaps.
    square = [[0, 0], [30, 0], [60, 0], [60, 30], [60, 60], [30, 60], [0, 60], [0, 30]]
    positions = (0...10).map { |step| [-300 + step * 30, 0] } +
                (0..24).map { |step| square[step % square.size] } +
                (1..10).map { |step| [0, -step * 30] }
    meters_per_longitude_degree = 111_320 * Math.cos(-40 * Math::PI / 180)

    positions.each_with_index.map do |(east, north), index|
      lon = -140 + east / meters_per_longitude_degree
      lat = -40 + north / 111_320.0
      create(:point, user: user, tracker_id: 'synthetic-compact-walk',
                     timestamp: start_timestamp + index * 30, lonlat: "POINT(#{lon} #{lat})",
                     velocity: 1, accuracy: 5, anomaly: false)
    end
  end

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
  end

  it 'returns every moving point in one SQL segment despite staying inside the stop radius' do
    feed = points

    segments = Track.segment_points_in_sql(user.id, feed.first.timestamp, feed.last.timestamp, 60)

    expect(segments.map { |segment| segment[:point_ids] }).to eq([feed.map(&:id)])
  end

  it 'keeps one track during bulk generation too' do
    feed = points
    session = Tracks::SessionManager.create_for_user(user.id)
    session.mark_started(1)
    chunk = { chunk_id: 'compact-walk', start_timestamp:, end_timestamp: feed.last.timestamp,
              buffer_start_timestamp: start_timestamp, buffer_end_timestamp: feed.last.timestamp }
    Tracks::TimeChunkProcessorJob.perform_now(user.id, session.session_id, chunk)

    expect(feed.first.reload.track_id).to be_present
    expect(feed.map { |point| point.reload.track_id }.uniq).to eq([feed.first.track_id])
  ensure
    session&.cleanup_session
  end

  it 'preserves a visit when the same fixes have no corroborating motion' do
    feed = points
    user.points.update_all(velocity: '0')

    segments = Track.segment_points_in_sql(user.id, feed.first.timestamp, feed.last.timestamp, 60)

    expect(segments.size).to eq(2)
  end

  it 'assigns the entire uninterrupted walk to one track during incremental generation' do
    feed = points

    travel_to(Time.zone.at(feed.last.timestamp)) do
      Tracks::IncrementalGenerator.new(user).call
    end

    expect(feed.first.reload.track_id).to be_present
    expect(feed.map { |point| point.reload.track_id }.uniq).to eq([feed.first.track_id])
  end
end
