# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Continuous walking in a compact area keeps all track points', type: :request do
  include ActiveSupport::Testing::TimeHelpers
  include ActiveJob::TestHelper

  let(:user) do
    create(:user, settings: { 'timezone' => 'UTC', 'minutes_between_routes' => 60,
                              'visit_min_duration_minutes' => 5, 'visit_radius_meters' => 100 })
  end
  let(:start_timestamp) { 10.days.ago.beginning_of_day.to_i }
  let(:speed) { 1 }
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
                     velocity: speed, accuracy: 5, anomaly: false, created_at: 10.days.ago)
    end
  end

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
  end

  shared_examples 'a continuous walk' do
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
  end

  include_examples 'a continuous walk'

  context 'when the tracker does not report speed' do
    let(:speed) { nil }

    include_examples 'a continuous walk'

    it 'still respects a recorded stop among missing speeds' do
      feed = points
      feed[20].update_column(:velocity, '0')

      segments = Track.segment_points_in_sql(user.id, feed.first.timestamp, feed.last.timestamp, 60)

      expect(segments.size).to eq(2)
    end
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

  it 'recovers the missing walk without publishing the private leg on the shared arrival' do
    feed = points
    arrival = track_over(feed[0..17])
    arrival.update_columns(created_at: 9.days.ago)
    user.points.where(id: feed[18..].map(&:id)).update_all(created_at: 6.days.ago)
    track_over(feed[33..])
    link = create(:shared_link, user:, resource_type: :track, resource_id: arrival.id, created_at: 8.days.ago)
    get "/api/v1/shared/#{link.id}/points"
    original = response.parsed_body
    expect(original.size).to eq(18)
    clear_enqueued_jobs

    perform_enqueued_jobs { DataMigrations::ReattachUntrackedPointsJob.perform_now(include_trackless: true) }

    expect(user.points.where(track_id: nil)).to be_empty
    get "/api/v1/shared/#{link.id}/points"
    expect(response.parsed_body).to eq(original)
    expect(link.reload.resource_id).to eq(arrival.id)

    Tracks::IncrementalGenerator.new(user).call
    get "/api/v1/shared/#{link.id}/points"
    expect(response.parsed_body).to eq(original)

    perform_enqueued_jobs do
      Points::Intake.call(user_id: user.id, payloads: [
                            { timestamp: 3.days.ago.to_i, lonlat: 'POINT(-141 -40)', tracker_id: 'other' },
                            { timestamp: 3.days.ago.to_i + 60, lonlat: 'POINT(-141.01 -40)', tracker_id: 'other' }
                          ])
    end
    get "/api/v1/shared/#{link.id}/points"
    expect(response.parsed_body).to eq(original)
  end

  def track_over(part)
    coordinates = part.map { |point| "#{point.lon} #{point.lat}" }.join(', ')
    track = create(:track, user:, tracker_id: part.first.tracker_id, original_path: "LINESTRING(#{coordinates})",
                           start_at: Time.zone.at(part.first.timestamp), end_at: Time.zone.at(part.last.timestamp),
                           created_at: 5.days.ago)
    user.points.where(id: part.map(&:id)).update_all(track_id: track.id)
    track
  end
end
