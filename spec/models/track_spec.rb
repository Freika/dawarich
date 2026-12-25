# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Track, type: :model do
  describe '.segment_points_in_sql' do
    let(:user) { create(:user, settings: { 'visit_min_duration_minutes' => 60 }) }
    let(:base_time) { Time.utc(2025, 2, 10, 18).to_i }

    [12, 24].each do |stop_intervals|
      it "#{stop_intervals == 12 ? 'keeps' : 'splits'} a stop of #{stop_intervals * 5} minutes" do
        points = (0..(stop_intervals + 4)).map do |index|
          step = index <= 2 ? index : [2, index - stop_intervals].max
          create(:point, user: user, tracker_id: 'synthetic-feed', timestamp: base_time + index * 300,
                         lonlat: "POINT(#{-140.0 + step * 0.002} -40.0)")
        end

        segments = described_class.get_segments_with_points(user.id, base_time, points.last.timestamp, 60)

        expected = stop_intervals == 12 ? [points] : [points.first(3), points.last(3)]
        expect(segments.map { |segment| segment[:points] }).to eq(expected)
      end
    end

    it 'keeps a densely sampled journey whose steps are each shorter than the stationary radius' do
      points = (0..240).map do |index|
        create(:point, user: user, tracker_id: 'synthetic-feed', timestamp: base_time + index * 10,
                       lonlat: "POINT(#{-140.0 + index * 0.00075} -40.0)")
      end

      segments = described_class.get_segments_with_points(user.id, base_time, points.last.timestamp, 30)

      expect(segments.map { |segment| segment[:points] }).to eq([points])
    end

    it 'splits at a long jittery stop reached by a densely sampled approach' do
      create_point = lambda do |timestamp, lon, lat = -40.0|
        create(:point, user: user, tracker_id: 'synthetic-feed', timestamp: timestamp, lonlat: "POINT(#{lon} #{lat})")
      end
      approach = (0..59).map { |index| create_point.call(base_time + index * 10, -140.0 + index * 0.00075) }
      stop = (1..60).map do |minute|
        create_point.call(approach.last.timestamp + minute * 60, approach.last.lon,
                          -40.0 + (minute.even? ? 0.0002 : -0.0002))
      end
      departure = (1..30).map do |index|
        create_point.call(stop.last.timestamp + index * 10, approach.last.lon + index * 0.0015)
      end

      segments = described_class.get_segments_with_points(user.id, base_time, departure.last.timestamp, 30)
                                .map { |segment| segment[:points] }

      expect(segments.size).to eq(2)
      expect(segments.first).to eq(approach.first(segments.first.size))
      expect(segments.first.size).to be >= approach.size - 1
      expect(segments.last).to eq([stop.last] + departure)
    end

    it 'finds no journey when the window opens in the middle of a long stop' do
      stop = (0..36).map do |index|
        create(:point, user: user, tracker_id: 'synthetic-feed', timestamp: base_time + index * 300,
                       lonlat: 'POINT(-140.0 -40.0)')
      end
      create(:point, user: user, tracker_id: 'synthetic-feed', timestamp: base_time + 3610,
                     lonlat: 'POINT(-140.0 -40.0)')

      segments = described_class.get_segments_with_points(user.id, base_time + 3600, stop.last.timestamp, 30)

      expect(segments).to be_empty
    end

    it 'keeps untracked points on both sides of an existing track in separate segments' do
      points = (0..39).map do |index|
        create(:point, user: user, tracker_id: 'synthetic-feed', timestamp: base_time + index * 60,
                       lonlat: "POINT(#{-140.0 + index * 0.001} -40.0)")
      end
      track = create(:track, user: user, tracker_id: 'synthetic-feed')
      Point.where(id: points[10..29].map(&:id)).update_all(track_id: track.id)

      segments = described_class.get_segments_with_points(user.id, base_time, points.last.timestamp, 30,
                                                          untracked_only: true)

      expect(segments.map { |segment| segment[:points] }).to eq([points.first(10), points.last(10)])
    end
  end

  describe 'associations' do
    it { is_expected.to belong_to(:user) }
    it { is_expected.to have_many(:points).dependent(:nullify) }
    it { is_expected.to have_many(:track_segments).dependent(:destroy) }
  end

  describe '.delete_orphaned' do
    let(:user) { create(:user) }

    it 'deletes the tracks and their segments' do
      orphan = create(:track, user: user)
      create(:track_segment, track: orphan)

      expect { Track.delete_orphaned([orphan.id]) }
        .to change { Track.exists?(orphan.id) }.from(true).to(false)
      expect(TrackSegment.where(track_id: orphan.id)).to be_empty
    end

    it 'broadcasts a destroyed event to the owner for each deleted track' do
      orphan = create(:track, user: user)

      expect { Track.delete_orphaned([orphan.id]) }
        .to(have_broadcasted_to(user).from_channel(TracksChannel)
        .with { |data| expect(data).to include('action' => 'destroyed', 'track_id' => orphan.id) })
    end

    it 'returns the number of tracks deleted' do
      orphans = create_list(:track, 2, user: user)

      expect(Track.delete_orphaned(orphans.map(&:id))).to eq(2)
    end

    it 'spares tracks that still have points' do
      track = create(:track, user: user)
      segment = create(:track_segment, track: track)
      create(:point, user: user, track: track)

      expect(Track.delete_orphaned([track.id])).to eq(0)
      expect(Track.exists?(track.id)).to be true
      expect(TrackSegment.exists?(segment.id)).to be true
    end

    it 'deletes only the point-less tracks in a mixed batch' do
      orphan = create(:track, user: user)
      kept = create(:track, user: user)
      create(:point, user: user, track: kept)

      expect(Track.delete_orphaned([orphan.id, kept.id])).to eq(1)
      expect(Track.exists?(orphan.id)).to be false
      expect(Track.exists?(kept.id)).to be true
    end

    it 'does not broadcast for empty input' do
      expect { Track.delete_orphaned([]) }
        .not_to have_broadcasted_to(user).from_channel(TracksChannel)
    end
  end

  describe 'points foreign key' do
    let(:user) { create(:user) }

    it 'refuses to delete a track that still has points' do
      track = create(:track, user: user)
      create(:point, user: user, track: track)

      expect { Track.where(id: track.id).delete_all }
        .to raise_error(ActiveRecord::InvalidForeignKey)
    end

    it 'allows destroy, which nullifies the points first' do
      track = create(:track, user: user)
      point = create(:point, user: user, track: track)

      expect { track.destroy }.not_to raise_error
      expect(point.reload.track_id).to be_nil
    end
  end

  describe 'enums' do
    it do
      is_expected.to define_enum_for(:dominant_mode)
        .with_values(
          unknown: 0,
          stationary: 1,
          walking: 2,
          running: 3,
          cycling: 4,
          driving: 5,
          bus: 6,
          train: 7,
          flying: 8,
          boat: 9,
          motorcycle: 10
        )
        .with_prefix(true)
    end

    it do
      is_expected.to define_enum_for(:map_matching_status)
        .with_values(pending: 0, matched: 1, partial: 2, rejected: 3, skipped: 4, failed: 5)
        .with_prefix(true)
    end
  end

  it 'invalidates the entire matching result when the recorded path changes' do
    track = create(:track, matched_path: 'MULTILINESTRING((1 1, 2 2))', map_matching_status: :matched,
                           map_matching_input_digest: 'previous', map_matching_data: { policy_version: 1 },
                           map_matched_at: Time.current)
    track.update!(original_path: 'LINESTRING(1 1, 3 3)')

    expect(track.reload).to have_attributes(matched_path: nil, map_matching_status: nil,
                                            map_matching_input_digest: nil, map_matching_data: {}, map_matched_at: nil)
  end

  describe '#map_matching_result?' do
    let(:matched_path) { 'MULTILINESTRING((-74.006 40.7128, -74.007 40.713))' }

    it 'is true for stored matched and partial results' do
      expect(build(:track, matched_path: matched_path, map_matching_status: :matched)).to be_map_matching_result
      expect(build(:track, matched_path: matched_path, map_matching_status: :partial)).to be_map_matching_result
    end

    it 'is false without displayable geometry' do
      expect(build(:track, map_matching_status: :matched)).not_to be_map_matching_result
      expect(build(:track, matched_path: matched_path, map_matching_status: :pending)).not_to be_map_matching_result
    end
  end

  describe 'validations' do
    subject { build(:track) }

    it { is_expected.to validate_presence_of(:start_at) }
    it { is_expected.to validate_presence_of(:end_at) }
    it { is_expected.to validate_presence_of(:original_path) }
    it { is_expected.to validate_numericality_of(:distance).is_greater_than_or_equal_to(0) }
    it { is_expected.to validate_numericality_of(:avg_speed).is_greater_than_or_equal_to(0) }
    it { is_expected.to validate_numericality_of(:duration).is_greater_than_or_equal_to(0) }
  end

  describe '.avg_speed_kmh' do
    it 'returns 0 for non-positive duration' do
      expect(Track.avg_speed_kmh(1000, 0)).to eq(0.0)
      expect(Track.avg_speed_kmh(1000, -10)).to eq(0.0)
    end

    it 'returns 0 for non-positive distance' do
      expect(Track.avg_speed_kmh(0, 60)).to eq(0.0)
      expect(Track.avg_speed_kmh(-100, 60)).to eq(0.0)
    end

    it 'converts m/s to km/h with two-decimal precision' do
      expect(Track.avg_speed_kmh(10_000, 3600)).to eq(10.0)
      expect(Track.avg_speed_kmh(21_355, 5076)).to be_within(0.01).of(15.14)
    end

    it 'caps at the column precision limit' do
      expect(Track.avg_speed_kmh(10**12, 1)).to eq(999_999.99)
    end
  end

  describe '.last_for_day' do
    let(:user) { create(:user) }
    let(:other_user) { create(:user) }
    let(:target_day) { Date.current }

    context 'when user has tracks on the target day' do
      let!(:early_track) do
        create(:track, user: user,
               start_at: target_day.beginning_of_day + 1.hour,
               end_at: target_day.beginning_of_day + 2.hours)
      end

      let!(:late_track) do
        create(:track, user: user,
               start_at: target_day.beginning_of_day + 3.hours,
               end_at: target_day.beginning_of_day + 4.hours)
      end

      let!(:other_user_track) do
        create(:track, user: other_user,
               start_at: target_day.beginning_of_day + 5.hours,
               end_at: target_day.beginning_of_day + 6.hours)
      end

      it 'returns the track that ends latest on that day for the user' do
        result = Track.last_for_day(user, target_day)
        expect(result).to eq(late_track)
      end

      it 'does not return tracks from other users' do
        result = Track.last_for_day(user, target_day)
        expect(result).not_to eq(other_user_track)
      end
    end

    context 'when user has tracks on different days' do
      let!(:yesterday_track) do
        create(:track, user: user,
               start_at: target_day.yesterday.beginning_of_day + 1.hour,
               end_at: target_day.yesterday.beginning_of_day + 2.hours)
      end

      let!(:tomorrow_track) do
        create(:track, user: user,
               start_at: target_day.tomorrow.beginning_of_day + 1.hour,
               end_at: target_day.tomorrow.beginning_of_day + 2.hours)
      end

      let!(:target_day_track) do
        create(:track, user: user,
               start_at: target_day.beginning_of_day + 1.hour,
               end_at: target_day.beginning_of_day + 2.hours)
      end

      it 'returns only the track from the target day' do
        result = Track.last_for_day(user, target_day)
        expect(result).to eq(target_day_track)
      end
    end

    context 'when user has no tracks on the target day' do
      let!(:yesterday_track) do
        create(:track, user: user,
               start_at: target_day.yesterday.beginning_of_day + 1.hour,
               end_at: target_day.yesterday.beginning_of_day + 2.hours)
      end

      it 'returns nil' do
        result = Track.last_for_day(user, target_day)
        expect(result).to be_nil
      end
    end

    context 'when passing a Time object instead of Date' do
      let!(:track) do
        create(:track, user: user,
               start_at: target_day.beginning_of_day + 1.hour,
               end_at: target_day.beginning_of_day + 2.hours)
      end

      it 'correctly handles Time objects' do
        result = Track.last_for_day(user, target_day.to_time)
        expect(result).to eq(track)
      end
    end

    context 'when track spans midnight' do
      let!(:spanning_track) do
        create(:track, user: user,
               start_at: target_day.beginning_of_day - 1.hour,
               end_at: target_day.beginning_of_day + 1.hour)
      end

      it 'includes tracks that end on the target day' do
        result = Track.last_for_day(user, target_day)
        expect(result).to eq(spanning_track)
      end
    end
  end

  describe 'scopes' do
    let(:user) { create(:user) }

    describe '.by_mode' do
      let!(:walking_track) { create(:track, user: user, dominant_mode: :walking) }
      let!(:driving_track) { create(:track, user: user, dominant_mode: :driving) }

      it 'returns tracks with the specified mode' do
        expect(Track.by_mode(:walking)).to include(walking_track)
        expect(Track.by_mode(:walking)).not_to include(driving_track)
      end
    end

    describe '.with_unknown_mode' do
      let!(:unknown_track) { create(:track, user: user, dominant_mode: :unknown) }
      let!(:walking_track) { create(:track, user: user, dominant_mode: :walking) }

      it 'returns only tracks with unknown mode' do
        expect(Track.with_unknown_mode).to include(unknown_track)
        expect(Track.with_unknown_mode).not_to include(walking_track)
      end
    end

    describe '.with_detected_mode' do
      let!(:unknown_track) { create(:track, user: user, dominant_mode: :unknown) }
      let!(:walking_track) { create(:track, user: user, dominant_mode: :walking) }

      it 'returns only tracks with detected mode' do
        expect(Track.with_detected_mode).to include(walking_track)
        expect(Track.with_detected_mode).not_to include(unknown_track)
      end
    end

    describe '.without_phantom_stationary' do
      let!(:driving_with_zero_distance)  { create(:track, user: user, dominant_mode: :driving, distance: 0) }
      let!(:stationary_below_threshold)  { create(:track, user: user, dominant_mode: :stationary, distance: 50) }
      let!(:stationary_at_threshold)     { create(:track, user: user, dominant_mode: :stationary, distance: 100) }
      let!(:stationary_above_threshold)  { create(:track, user: user, dominant_mode: :stationary, distance: 250) }

      subject(:scope) { Track.without_phantom_stationary(100) }

      it 'keeps non-stationary tracks regardless of distance' do
        expect(scope).to include(driving_with_zero_distance)
      end

      it 'excludes stationary tracks below the threshold' do
        expect(scope).not_to include(stationary_below_threshold)
      end

      it 'keeps stationary tracks at or above the threshold' do
        expect(scope).to include(stationary_at_threshold)
        expect(scope).to include(stationary_above_threshold)
      end
    end
  end

  describe '#activity_breakdown' do
    let(:user) { create(:user) }
    let(:track) { create(:track, user: user) }

    context 'when track has no segments' do
      it 'returns empty hash' do
        expect(track.activity_breakdown).to eq({})
      end
    end

    context 'when track has segments' do
      before do
        create(:track_segment, track: track, transportation_mode: :walking, duration: 600)
        create(:track_segment, track: track, transportation_mode: :driving, duration: 1200)
        create(:track_segment, track: track, transportation_mode: :walking, duration: 300)
      end

      it 'returns duration grouped by mode' do
        breakdown = track.activity_breakdown
        expect(breakdown['walking']).to eq(900)
        expect(breakdown['driving']).to eq(1200)
      end
    end
  end

  describe '#update_dominant_mode!' do
    let(:user) { create(:user) }
    let(:track) { create(:track, user: user, dominant_mode: :unknown) }

    context 'when track has no segments' do
      it 'sets dominant_mode to unknown' do
        track.update_dominant_mode!
        expect(track.reload.dominant_mode).to eq('unknown')
      end
    end

    context 'when track has segments' do
      before do
        create(:track_segment, track: track, transportation_mode: :walking, duration: 600)
        create(:track_segment, track: track, transportation_mode: :driving, duration: 1200)
      end

      it 'sets dominant_mode to the mode with longest duration' do
        track.update_dominant_mode!
        expect(track.reload.dominant_mode).to eq('driving')
      end
    end

    context 'when a stationary keepalive segment outlasts a moving segment' do
      before do
        create(:track_segment, track: track, transportation_mode: :stationary,
                               distance: 50, duration: 3600)
        create(:track_segment, track: track, transportation_mode: :driving,
                               distance: 3000, duration: 1800)
      end

      it 'picks the moving mode even though stationary lasts longer' do
        track.update_dominant_mode!
        expect(track.reload.dominant_mode).to eq('driving')
      end
    end

    context 'when only a stationary segment exists' do
      before do
        create(:track_segment, track: track, transportation_mode: :stationary,
                               distance: 5, duration: 1800)
      end

      it 'sets dominant_mode to stationary' do
        track.update_dominant_mode!
        expect(track.reload.dominant_mode).to eq('stationary')
      end
    end

    context 'when an unknown segment outdistances a real moving segment' do
      before do
        create(:track_segment, track: track, transportation_mode: :unknown,
                               distance: 200, duration: 60)
        create(:track_segment, track: track, transportation_mode: :driving,
                               distance: 60, duration: 30)
      end

      it 'prefers the real moving mode over unknown' do
        track.update_dominant_mode!
        expect(track.reload.dominant_mode).to eq('driving')
      end
    end
  end

  describe 'Calculateable concern' do
    let(:user) { create(:user) }
    let(:track) { create(:track, user: user, distance: 1000, avg_speed: 25, duration: 3600) }
    let!(:points) do
      [
        create(:point, user: user, track: track, lonlat: 'POINT(13.404954 52.520008)', timestamp: 1.hour.ago.to_i),
        create(:point, user: user, track: track, lonlat: 'POINT(13.405954 52.521008)', timestamp: 30.minutes.ago.to_i),
        create(:point, user: user, track: track, lonlat: 'POINT(13.406954 52.522008)', timestamp: Time.current.to_i)
      ]
    end

    describe '#calculate_path' do
      it 'updates the original_path with calculated path' do
        original_path_before = track.original_path
        track.calculate_path

        expect(track.original_path).not_to eq(original_path_before)
        expect(track.original_path).to be_present
      end
    end

    describe '#calculate_distance' do
      it 'updates the distance based on points' do
        track.calculate_distance

        expect(track.distance).to be > 0
        expect(track.distance).to be_a(Numeric)
      end

      it 'stores distance in meters consistently' do
        allow(Point).to receive(:total_distance).and_return(1500) # 1500 meters

        track.calculate_distance

        expect(track.distance).to eq(1500) # Should be stored as meters regardless of user unit preference
      end
    end

    describe '#recalculate_distance!' do
      it 'recalculates and saves the distance' do
        original_distance = track.distance

        track.recalculate_distance!

        track.reload
        expect(track.distance).not_to eq(original_distance)
      end
    end

    describe '#recalculate_path!' do
      it 'recalculates and saves the path' do
        original_path = track.original_path

        track.recalculate_path!

        track.reload
        expect(track.original_path).not_to eq(original_path)
      end
    end

    describe '#recalculate_path_and_distance!' do
      it 'recalculates both path and distance and saves' do
        original_distance = track.distance
        original_path = track.original_path

        track.recalculate_path_and_distance!

        track.reload
        expect(track.distance).not_to eq(original_distance)
        expect(track.original_path).not_to eq(original_path)
      end
    end
  end
end
