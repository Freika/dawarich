# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Tracks split at visits shorter than the route gap' do
  include ActiveSupport::Testing::TimeHelpers

  let(:start_timestamp) { Time.utc(2025, 2, 10, 9).to_i }

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
  end

  context 'with the default 30-minute route gap and 5-minute visits' do
    let(:user) { stop_user }

    it 'ends the arrival track at a 10-minute stop in bulk generation' do
      feed = stop_rows(10).map { |minute, lon| create_stop_point(user, minute, lon) }

      process_bulk(user, feed)

      expect_split_at_stop(feed, 10)
    end

    it 'ends the arrival track at a 10-minute stop in realtime generation' do
      feed = stop_rows(10).map do |minute, lon|
        travel_to(Time.zone.at(start_timestamp + minute * 60)) do
          point = create_stop_point(user, minute, lon)
          Tracks::IncrementalGenerator.new(user).call
          point
        end
      end

      expect_split_at_stop(feed[0...-10], 10)
    end

    context 'when the phone resumes in motion after a silent visit' do
      let(:approach) { (0..20).map { |i| create_stop_point(user, i, -140 + i * 0.0015) } }

      def record_departure(pause)
        start = approach.last.timestamp + pause
        offsets = [[0, 0, 1], [30, 10, 1], [90, 15, 6]] + (1..20).map { |i| [90 + i * 2, 15 + i * 16, 8] }
        offsets.each_slice(4).flat_map do |batch|
          points = batch.map do |seconds, meters, speed|
            create(:point, user:, tracker_id: 'synthetic-short-visit', timestamp: start + seconds,
                           lonlat: "POINT(-139.97 #{-40 + meters / 111_320.0})", velocity: speed)
          end
          yield points.last if block_given?
          points
        end
      end

      def generated_tracks
        user.tracks.order(:start_at).map { |track| track.points.order(:timestamp).ids }
      end

      it 'keeps every moving point in SQL segmentation and bulk generation' do
        departure = record_departure(480)
        expected = [approach.map(&:id), departure.map(&:id)]

        segments = Track.segment_points_in_sql(user.id, approach.first.timestamp, departure.last.timestamp, 30)
        expect(segments.pluck(:point_ids)).to eq(expected)

        process_bulk(user, approach + departure)
        expect(generated_tracks).to eq(expected)
      end

      it 'keeps every moving point in realtime at the five-minute visit threshold' do
        travel_to(Time.zone.at(approach.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
        departure = record_departure(300) do |last|
          travel_to(Time.zone.at(last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
        end

        expect(generated_tracks).to eq([approach.map(&:id), departure.map(&:id)])
      end
    end

    it 'keeps a 3-minute stop inside one track' do
      feed = stop_rows(3).map { |minute, lon| create_stop_point(user, minute, lon) }

      process_bulk(user, feed)

      expect(feed.first.reload.track_id).to be_present
      expect(feed.last.reload.track_id).to eq(feed.first.track_id)
    end

    it 'shows separate journeys around the visit on the timeline' do
      feed = stop_rows(10).map { |minute, lon| create_stop_point(user, minute, lon) }
      process_bulk(user, feed)
      create(:visit, user: user, name: 'Synthetic stop', status: :confirmed,
                     started_at: Time.zone.at(feed[30].timestamp), ended_at: Time.zone.at(feed[40].timestamp),
                     duration: 10)

      day = Time.zone.at(start_timestamp)
      entries = Timeline::DayAssembler.new(user, start_at: day.beginning_of_day.iso8601,
                                                 end_at: day.end_of_day.iso8601,
                                                 privacy_zone_masker: Maps::PrivacyZoneMasker.none).call.first[:entries]

      expect(entries.map { |entry| entry[:type] }).to eq(%w[journey visit journey])
    end
  end

  context 'when a walker turns off the street for a brief stop at a doorway' do
    let(:user) { stop_user('visit_min_duration_minutes' => 5, 'visit_radius_meters' => 100) }
    let(:pause_seconds) { 240 }
    let(:drift) { 0 }

    # Synthetic offsets in metres, sampled every 15 seconds at 1 m/s. Turn
    # east to the door, pause, return to the street and keep walking north.
    let(:positions) do
      approach = (-40..0).map { |step| [0, step * 15, 1] }
      rest = Array.new(pause_seconds / 15) { |i| [15 + (i.odd? ? drift : 0), 0, 0] }
      departure = (0..40).map { |step| [0, step * 15, 1] }
      approach + [[15, 0, 1]] + rest + departure
    end

    def record_walk
      meters_per_lon_degree = 111_320 * Math.cos(-40 * Math::PI / 180)
      positions.each_with_index.each_slice(8).flat_map do |batch|
        points = batch.map do |(east, north, speed), index|
          lon = -140 + east / meters_per_lon_degree
          lat = -40 + north / 111_320.0
          create(:point, user:, tracker_id: 'synthetic-doorway', timestamp: start_timestamp + index * 15,
                         lonlat: "POINT(#{lon} #{lat})", velocity: speed, accuracy: 5, anomaly: false)
        end
        yield points if block_given?
        points
      end
    end

    def expect_walk_preserved
      walking_seconds = positions.each_with_index.filter_map { |(_, _, speed), i| i * 15 if speed.positive? }
      tracked_seconds = user.points.where.not(track_id: nil).pluck(:timestamp).map { |time| time - start_timestamp }
      expect(walking_seconds - tracked_seconds).to eq([])
      expect(user.tracks.count).to eq(1)
    end

    it 'keeps the approach and departure in generated tracks after a bulk rebuild' do
      process_bulk(user, record_walk)

      expect_walk_preserved
    end

    it 'keeps the approach and departure when new points arrive every two minutes' do
      record_walk do |batch|
        travel_to(Time.zone.at(batch.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      end

      expect_walk_preserved
    end

    context 'with eight metres of GPS drift during a pause' do
      let(:drift) { 8 }
      let(:pause_seconds) { 270 }

      it 'keeps the walk together just below the visit minimum' do
        process_bulk(user, record_walk)

        expect_walk_preserved
      end

      it 'keeps the walk together as the phone reports it' do
        record_walk do |batch|
          travel_to(Time.zone.at(batch.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
        end

        expect_walk_preserved
      end

      context 'at the visit minimum' do
        let(:pause_seconds) { 300 }

        it 'still separates the journeys' do
          process_bulk(user, record_walk)

          expect(user.tracks.count).to eq(2)
        end
      end
    end

    context 'with a one-minute pause' do
      let(:pause_seconds) { 60 }

      it 'keeps the entire detour in one track' do
        process_bulk(user, record_walk)

        expect(user.points.distinct.pluck(:track_id)).to match([be_present])
      end
    end
  end

  context 'with a logger that reports every 15 minutes while stationary' do
    let(:user) { stop_user }
    let(:rows) do
      stop_lon = -140.0 + 30 * 0.0015
      (0..30).map { |minute| [minute, -140.0 + minute * 0.0015] } +
        (1..8).map { |ping| [30 + ping * 15, stop_lon] } +
        (1..30).map { |step| [150 + step, stop_lon + step * 0.0015] }
    end

    it 'still ends the arrival track at a two-hour stop in bulk generation' do
      feed = rows.map { |minute, lon| create_stop_point(user, minute, lon) }

      process_bulk(user, feed)

      expect(feed.first.reload.track_id).to be_present
      expect(feed.last.reload.track_id).to be_present
      expect(feed.last.track_id).not_to eq(feed.first.track_id)
    end

    it 'still ends the arrival track at a two-hour stop in realtime generation' do
      feed = rows.map do |minute, lon|
        travel_to(Time.zone.at(start_timestamp + minute * 60)) do
          point = create_stop_point(user, minute, lon)
          Tracks::IncrementalGenerator.new(user).call
          point
        end
      end

      expect(feed.first.reload.track_id).to be_present
      expect(feed[-2].reload.track_id).to be_present
      expect(feed[-2].track_id).not_to eq(feed.first.track_id)
      expect(feed.first.track.end_at.to_i).to eq(feed[30].timestamp)
    end
  end

  it 'keeps a slow walk in one track when visits need only 1 minute' do
    user = stop_user('visit_min_duration_minutes' => 1)
    feed = (0..180).map do |step|
      create(:point, user: user, tracker_id: 'synthetic-short-visit', timestamp: start_timestamp + step * 10,
                     lonlat: "POINT(#{-140.0 + step * 0.00015} -40.0)")
    end

    process_bulk(user, feed)

    expect(feed.first.reload.track_id).to be_present
    expect(feed.map { |point| point.reload.track_id }.uniq).to eq([feed.first.track_id])
  end

  it 'keeps a 10-minute stop inside one track when visits need 15 minutes' do
    user = stop_user('visit_min_duration_minutes' => 15)
    feed = stop_rows(10).map { |minute, lon| create_stop_point(user, minute, lon) }

    process_bulk(user, feed)

    expect(feed.first.reload.track_id).to be_present
    expect(feed.last.reload.track_id).to eq(feed.first.track_id)
  end

  def stop_user(extra_settings = {})
    create(:user, settings: { 'timezone' => 'UTC', 'minutes_between_routes' => 30 }.merge(extra_settings))
  end

  # Thirty minutes of walking, a stop reported every minute, thirty more minutes of walking.
  # The coordinates are made up, in the South Pacific.
  def stop_rows(stop_minutes)
    stop_lon = -140.0 + 30 * 0.0015
    (0..30).map { |minute| [minute, -140.0 + minute * 0.0015] } +
      (31..(30 + stop_minutes)).map { |minute| [minute, stop_lon] } +
      (1..30).map { |step| [30 + stop_minutes + step, stop_lon + step * 0.0015] }
  end

  def create_stop_point(owner, minute, lon)
    create(:point, user: owner, tracker_id: 'synthetic-short-visit',
                   timestamp: start_timestamp + minute * 60, lonlat: "POINT(#{lon} -40.0)")
  end

  def expect_split_at_stop(feed, stop_minutes)
    arrival_track = feed.first.reload.track
    departure_track = feed.last.reload.track

    expect(arrival_track).to be_present
    expect(departure_track).to be_present
    expect(departure_track.id).not_to eq(arrival_track.id)
    expect(arrival_track.end_at.to_i).to eq(feed[30].timestamp)
    expect(departure_track.start_at.to_i).to eq(feed[30 + stop_minutes].timestamp)
  end

  def process_bulk(owner, feed)
    chunk = {
      chunk_id: SecureRandom.uuid,
      start_timestamp: start_timestamp, end_timestamp: feed.last.timestamp,
      buffer_start_timestamp: start_timestamp, buffer_end_timestamp: feed.last.timestamp
    }
    session = Tracks::SessionManager.create_for_user(owner.id)
    session.mark_started(1)
    travel_to(Time.zone.at(feed.last.timestamp)) do
      Tracks::TimeChunkProcessorJob.perform_now(owner.id, session.session_id, chunk)
      Tracks::BoundaryDetector.new(owner).resolve_cross_chunk_tracks
    end
    session.cleanup_session
  end
end
