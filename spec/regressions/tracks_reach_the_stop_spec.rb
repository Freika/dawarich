# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Tracks reach the stops they connect' do
  include ActiveSupport::Testing::TimeHelpers

  # Made-up coordinates in the South Pacific. Offsets are meters east and north of a home.
  let(:latitude) { -40.0 }
  let(:meters_per_lon_degree) { 111_320 * Math.cos(latitude * Math::PI / 180) }
  let(:start_timestamp) { Time.utc(2025, 2, 10, 9).to_i }
  let(:user) do
    create(:user, settings: { 'timezone' => 'UTC', 'minutes_between_routes' => 30,
                              'visit_min_duration_minutes' => 5, 'visit_radius_meters' => 100 })
  end

  # A report every 30 seconds: an hour at home, a walk to a block 300 m away, a slow stroll
  # around it at 0.5 m/s, the walk back, and another hour at home.
  let(:home) { [[0, 0], [4, 3], [-5, 2], [2, -6], [-3, -4]] }
  let(:walk_out) { (1..9).map { |step| [-step * 30, step * 15] } }
  let(:stroll) do
    (1..10).map { |step| [-270 - step * 15, 135] } + (1..12).map { |step| [-420, 135 + step * 15] } +
      (1..10).map { |step| [-420 + step * 15, 315] } + (1..12).map { |step| [-270, 315 - step * 15] }
  end
  let(:offsets) { stay(home, 120) + walk_out + stroll + walk_out.reverse + stay(home, 120) }
  let(:walk_indexes) { (120...(offsets.size - 120)).to_a }

  before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

  shared_examples 'a complete walk' do
    it 'leaves no point of the walk without a track' do
      missing = walk_indexes.reject { |index| feed[index].reload.track_id }

      expect(missing.map { |index| offsets[index] }).to eq([])
    end

    it 'starts and ends the walk at home' do
      tracks = user.tracks.order(:start_at).to_a

      expect(home_distance(tracks.first.points.order(:timestamp).first)).to be <= 25
      expect(home_distance(tracks.last.points.order(:timestamp).last)).to be <= 25
    end

    it 'keeps the hours at home out of the tracks' do
      expect(user.tracks.map(&:duration)).to all(be < 40.minutes.to_i)
      expect((feed.first(100) + feed.last(100)).map { |point| point.reload.track_id }).to all(be_nil)
    end
  end

  context 'with bulk generation' do
    let!(:feed) { offsets.each_with_index.map { |offset, index| create_report(index, offset) } }

    before { process_bulk(feed) }

    it_behaves_like 'a complete walk'
  end

  context 'with realtime generation' do
    let!(:feed) do
      offsets.each_with_index.map do |offset, index|
        travel_to(Time.zone.at(start_timestamp + index * 30)) do
          create_report(index, offset).tap { Tracks::IncrementalGenerator.new(user).call if (index % 4).zero? }
        end
      end
    end

    it 'leaves no point of the walk without a track' do
      missing = walk_indexes.reject { |index| feed[index].reload.track_id }

      expect(missing.map { |index| offsets[index] }).to eq([])
    end

    it 'starts the walk at home and keeps the hour before it out of the track' do
      first_track = feed[walk_indexes.first].reload.track

      expect(home_distance(first_track.points.order(:timestamp).first)).to be <= 25
      # As before this change, realtime needs the first five minutes of data to recognize a stop.
      expect(feed[10..100].map { |point| point.reload.track_id }).to all(be_nil)
    end
  end

  it 'keeps a visit where the phone wanders around one place, and leads the tracks up to it' do
    yard = [[0, 0], [30, 0], [60, 0], [60, 30], [60, 60], [30, 60], [0, 60], [0, 30]]
    rows = (0..40).map { |step| [-1170 + step * 30, 30] } + stay(yard, 40) + (1..40).map { |step| [30 + step * 30, 30] }
    feed = rows.each_with_index.map { |offset, index| create_report(index, offset) }
    process_bulk(feed)
    Visits::Detection::Runner.new(user, start_at: start_timestamp, end_at: feed.last.timestamp).call

    arrival, departure = user.tracks.order(:start_at).to_a
    expect(user.tracks.count).to eq(2)
    expect(user.visits.count).to eq(1)
    expect(arrival.end_at.to_i).to be_within(3.minutes).of(feed[41].timestamp)
    expect(departure.start_at.to_i).to be_within(3.minutes).of(feed[80].timestamp)
  end

  it 'keeps a slow walk longer than the route gap in its track' do
    # 600 m at 15 m a minute between two faster stretches.
    rows = (0..20).map { |step| [-1000 + step * 50, 0] } + (1..80).map { |step| [step * 7.5, 0] } +
           (1..20).map { |step| [600 + step * 50, 0] }
    feed = rows.each_with_index.map { |offset, index| create_report(index, offset) }
    process_bulk(feed)

    expect(feed.map { |point| point.reload.track_id }.uniq.size).to eq(1)
    expect(feed.first.track_id).to be_present
  end

  it 'does not take a GPS outlier during a night at home for a journey' do
    rows = (0..20).map { |step| [-1000 + step * 50, 0] } + stay(home, 400) + (1..20).map { |step| [step * 50, 0] }
    [100, 150, 200, 250, 300].each { |index| rows[index] = [120, 90] }
    feed = rows.each_with_index.map { |offset, index| create_report(index, offset) }
    process_bulk(feed)

    at_home = feed[40..400].map { |point| point.reload.track_id }
    expect(at_home.count(&:present?)).to be <= 15
  end

  it 'leaves two tracks around a stop of presence reports alone when the generation runs again' do
    rows = (0..20).map { |step| [-600 + step * 30, 0, nil] } +
           Array.new(20) { [0, 0, { 'action' => 'stationary_presence' }] } +
           (1..20).map { |step| [0, step * 30, nil] }
    feed = rows.each_with_index.map { |(east, north, motion), index| create_report(index, [east, north], motion) }
    2.times { process_bulk(feed, untracked_only: true) }

    expect(user.tracks.count).to eq(2)
    expect(feed.last.reload.track_id).not_to eq(feed.first.reload.track_id)
  end

  it 'keeps the departure apart when the phone reports only its presence during the stop' do
    rows = (0..20).map { |step| [-600 + step * 30, 0, nil] } +
           Array.new(20) { [0, 0, { 'action' => 'stationary_presence' }] } +
           (1..20).map { |step| [0, step * 30, nil] }
    feed = rows.each_with_index.map { |(east, north, motion), index| create_report(index, [east, north], motion) }

    travel_to(Time.zone.at(feed.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }

    expect(feed.first.reload.track_id).to be_present
    expect(feed.last.reload.track_id).to be_present
    expect(feed.last.track_id).not_to eq(feed.first.track_id)
  end

  def stay(pattern, count) = Array.new(count) { |index| pattern[index % pattern.size] }

  def create_report(index, offset, motion_data = nil)
    lon = -140.0 + offset[0] / meters_per_lon_degree
    lat = latitude + offset[1] / 111_320.0
    create(:point, user: user, tracker_id: 'synthetic-walk', timestamp: start_timestamp + index * 30,
                   lonlat: "POINT(#{lon} #{lat})", motion_data: motion_data || {})
  end

  def home_distance(point)
    Math.hypot((point.lon + 140.0) * meters_per_lon_degree, (point.lat - latitude) * 111_320)
  end

  def process_bulk(points, untracked_only: false)
    last = points.last.timestamp
    chunk = { chunk_id: SecureRandom.uuid, start_timestamp:, end_timestamp: last, untracked_only:,
              buffer_start_timestamp: start_timestamp, buffer_end_timestamp: last }
    session = Tracks::SessionManager.create_for_user(user.id)
    session.mark_started(1)
    travel_to(Time.zone.at(last)) do
      Tracks::TimeChunkProcessorJob.perform_now(user.id, session.session_id, chunk)
      Tracks::BoundaryDetector.new(user).resolve_cross_chunk_tracks
    end
    session.cleanup_session
  end
end
