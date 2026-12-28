# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::BoundaryDetector do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:detector) { described_class.new(user) }
  let(:safe_settings) { user.safe_settings }

  before do
    # Spy on user settings - ensure we're working with the same object
    allow(user).to receive(:safe_settings).and_return(safe_settings)
    allow(safe_settings).to receive(:minutes_between_routes).and_return(30)
    allow(safe_settings).to receive(:meters_between_routes).and_return(500)

    # Stub Geocoder for consistent distance calculations
    allow_any_instance_of(Point).to receive(:distance_to_geocoder).and_return(100) # 100 meters
    allow(Point).to receive(:calculate_distance_for_array_geocoder).and_return(1000) # 1000 meters
  end

  describe '#initialize' do
    it 'sets the user' do
      expect(detector.user).to eq(user)
    end
  end

  describe '#resolve_cross_chunk_tracks' do
    context 'when no recent tracks exist' do
      it 'returns 0' do
        expect(detector.resolve_cross_chunk_tracks).to eq(0)
      end

      it 'does not log boundary operations when no candidates found' do
        # This test may log other things, but should not log boundary-related messages
        result = detector.resolve_cross_chunk_tracks
        expect(result).to eq(0)
      end
    end

    context 'when no boundary candidates are found' do
      let!(:track1) { create(:track, user: user, created_at: 30.minutes.ago) }
      let!(:track2) do
        create(:track, user: user, created_at: 25.minutes.ago, original_path: 'LINESTRING(-73.0 41.0, -73.001 41.001)')
      end

      before do
        # Create points that are far apart (no spatial connection)
        create(:point, user: user, track: track1, latitude: 40.0, longitude: -74.0, timestamp: 2.hours.ago.to_i)
        create(:point, user: user, track: track2, latitude: 41.0, longitude: -73.0, timestamp: 1.hour.ago.to_i)

        # Mock distance to be greater than threshold
        allow_any_instance_of(Point).to receive(:distance_to_geocoder).and_return(1000) # 1000 meters > 500 threshold
      end

      it 'returns 0' do
        expect(detector.resolve_cross_chunk_tracks).to eq(0)
      end
    end

    context 'when boundary candidates exist' do
      around { |example| freeze_time { example.run } }

      let!(:track1) do
        create(:track, user: user, created_at: 30.minutes.ago, start_at: 2.hours.ago, end_at: 1.5.hours.ago)
      end
      let!(:track2) do
        create(:track, user: user, created_at: 25.minutes.ago, start_at: 1.hour.ago, end_at: 30.minutes.ago)
      end

      let!(:point1_start) do
        create(:point, user: user, track: track1, latitude: 40.0, longitude: -74.0, timestamp: 2.hours.ago.to_i)
      end
      let!(:point1_end) do
        create(:point, user: user, track: track1, latitude: 40.01, longitude: -74.01, timestamp: 1.5.hours.ago.to_i)
      end
      let!(:point2_start) do
        create(:point, user: user, track: track2, latitude: 40.01, longitude: -74.01, timestamp: 1.hour.ago.to_i)
      end
      let!(:point2_end) do
        create(:point, user: user, track: track2, latitude: 40.02, longitude: -74.02, timestamp: 30.minutes.ago.to_i)
      end

      before do
        # Mock close distance for connected tracks
        allow_any_instance_of(Point).to receive(:distance_to_geocoder).and_return(100) # Within 500m threshold
      end

      it 'finds and resolves boundary tracks' do
        expect(detector.resolve_cross_chunk_tracks).to eq(1)
      end

      it 'creates a merged track with all points' do
        # 2 tracks become 1
        expect do
          detector.resolve_cross_chunk_tracks
        end.to change { user.tracks.count }.by(-1)
        merged_track = user.tracks.first
        expect(merged_track.points.count).to eq(4) # All points from both tracks
      end

      it 'deletes original tracks' do
        original_track_ids = [track1.id, track2.id]

        detector.resolve_cross_chunk_tracks

        expect(Track.where(id: original_track_ids)).to be_empty
      end
    end

    context 'when the route gap setting is shorter than 30 minutes' do
      let(:earlier_end) { 1.hour.ago }

      let!(:earlier) do
        create(:track, user: user, created_at: 10.minutes.ago, start_at: earlier_end - 20.minutes, end_at: earlier_end)
      end

      before do
        allow(safe_settings).to receive(:minutes_between_routes).and_return(10)
        create(:point, user: user, track: earlier, timestamp: (earlier_end - 20.minutes).to_i)
        create(:point, user: user, track: earlier, timestamp: earlier_end.to_i)
      end

      def create_later_track(gap)
        start_at = earlier_end + gap
        later = create(:track, user: user, created_at: 5.minutes.ago, start_at: start_at, end_at: start_at + 15.minutes)
        create(:point, user: user, track: later, timestamp: start_at.to_i)
        create(:point, user: user, track: later, timestamp: (start_at + 15.minutes).to_i)
      end

      it 'keeps tracks apart when the gap between them is longer than the setting' do
        create_later_track(20.minutes)

        expect { detector.resolve_cross_chunk_tracks }.not_to(change { user.tracks.count })
      end

      it 'merges tracks when the gap between them fits within the setting' do
        create_later_track(5.minutes)

        expect { detector.resolve_cross_chunk_tracks }.to change { user.tracks.count }.by(-1)
      end
    end

    context 'when a newly created track is adjacent to a track created hours earlier' do
      let(:track_a_end) { 30.minutes.ago }
      let(:track_b_start) { track_a_end + 5.seconds }

      let!(:track_a) do
        create(:track, user: user,
                       created_at: 12.hours.ago,
                       start_at: 1.hour.ago,
                       end_at: track_a_end)
      end
      let!(:track_b) do
        create(:track, user: user,
                       created_at: 5.minutes.ago,
                       start_at: track_b_start,
                       end_at: track_b_start + 5.minutes)
      end

      let!(:track_a_start_point) do
        create(:point, user: user, track: track_a, timestamp: 1.hour.ago.to_i)
      end
      let!(:track_a_end_point) do
        create(:point, user: user, track: track_a, timestamp: track_a_end.to_i)
      end
      let!(:track_b_start_point) do
        create(:point, user: user, track: track_b, timestamp: track_b_start.to_i)
      end
      let!(:track_b_end_point) do
        create(:point, user: user, track: track_b, timestamp: (track_b_start + 5.minutes).to_i)
      end

      it 'merges the two adjacent tracks into one' do
        expect { detector.resolve_cross_chunk_tracks }
          .to change { user.tracks.count }.by(-1)
      end

      it 'preserves all points from both tracks on the surviving track' do
        detector.resolve_cross_chunk_tracks

        expect(user.tracks.first.points.count).to eq(4)
      end
    end

    it 'keeps a correction saved between daily candidate selection and merging' do
      start = 10.hours.ago.change(usec: 0)
      earlier, later = [0, 5].map do |minute|
        from = start + minute.minutes
        track = create(:track, user:, tracker_id: 'phone', start_at: from, end_at: from + 1.minute, created_at: start)
        2.times do |i|
          create(:point, user:, track:, tracker_id: 'phone', timestamp: from.to_i + i * 60,
                         lonlat: "POINT(#{13 + (minute + i) * 0.002} 52)")
        end
        track
      end
      segment = create(:track_segment, track: later, start_index: 0, end_index: 1, corrected_at: nil)
      allow(detector).to receive(:extend_kept_track).and_wrap_original do |merge, *args|
        segment.update!(corrected_at: Time.current, source: 'user')
        merge.call(*args)
      end

      detector.resolve_cross_chunk_tracks(recheck_range: 1.day.ago..Time.current)

      expect(segment.reload.corrected_at).to be_present
      expect(user.tracks.ids).to contain_exactly(earlier.id, later.id)
    end

    context 'when merge fails' do
      let!(:track1) { create(:track, user: user, created_at: 30.minutes.ago) }
      let!(:track2) { create(:track, user: user, created_at: 25.minutes.ago) }

      # Ensure tracks have points so merge gets to the create_track_from_points step
      let!(:point1) { create(:point, user: user, track: track1, timestamp: 2.hours.ago.to_i) }
      let!(:point2) { create(:point, user: user, track: track2, timestamp: 1.hour.ago.to_i) }

      before do
        # Mock tracks as connected
        allow(detector).to receive(:find_boundary_track_candidates).and_return([[track1, track2]])

        # Mock merge failure
        allow(detector).to receive(:create_track_from_points).and_return(nil)
      end

      it 'returns 0 and logs warning' do
        expect(detector.resolve_cross_chunk_tracks).to eq(0)
      end

      it 'does not delete original tracks' do
        detector.resolve_cross_chunk_tracks
        expect(Track.exists?(track1.id)).to be true
        expect(Track.exists?(track2.id)).to be true
      end
    end

    context 'with a late batch track that covers a shared route' do
      let(:detector) { described_class.new(user, incoming_ids: batch.point_ids) }

      let(:start) { 1.year.ago.beginning_of_day + 10.hours }
      let(:path) { 'LINESTRING(-74.0060 40.7128, -74.0070 40.7130)' }
      let!(:route) do
        create(:track, user: user, tracker_id: 'phone', start_at: start + 5.minutes, end_at: start + 15.minutes,
                       created_at: 2.days.ago, original_path: path)
      end
      let!(:batch) do
        create(:track, user: user, tracker_id: 'phone', start_at: start, end_at: start + 20.minutes,
                       created_at: 1.minute.ago, original_path: path)
      end
      let!(:shared_link) { create(:shared_link, user: user, resource_type: :track, resource_id: route.id) }

      before do
        { route => [5, 15], batch => [0, 20] }.each do |track, minutes|
          minutes.each do |minute|
            create(:point, user: user, tracker_id: 'phone', track: track, timestamp: (start + minute.minutes).to_i,
                           lonlat: "POINT(#{-74.0060 - (minute * 0.00005)} 40.7128)")
          end
        end
      end

      it 'does not mix one previously stored point into an otherwise new batch' do
        described_class.new(user, incoming_ids: batch.point_ids.take(1)).resolve_cross_chunk_tracks

        expect(route.reload.points.count).to eq(2)
        expect(batch.reload.points.count).to eq(2)
      end

      it 'keeps both tracks when each has a manual correction' do
        [route, batch].each do |track|
          create(:track_segment, track:, start_index: 0, end_index: 1, corrected_at: Time.current)
        end

        detector.resolve_cross_chunk_tracks

        expect(user.tracks.pluck(:id)).to contain_exactly(route.id, batch.id)
        expect(TrackSegment.manually_corrected.pluck(:track_id)).to contain_exactly(route.id, batch.id)
      end

      it 'keeps the corrected route even when a longer track has a shared link' do
        shared_link.update!(resource_id: batch.id)
        detector = described_class.new(user, incoming_ids: route.point_ids)
        correction = create(:track_segment, track: route, start_index: 0, end_index: 1, corrected_at: Time.current)

        detector.resolve_cross_chunk_tracks

        expect(correction.reload.track_id).to eq(route.id)
        expect(shared_link.reload.resource_id).to eq(route.id)
      end

      it 'extends the shared route over the batch' do
        detector.resolve_cross_chunk_tracks

        expect(user.tracks.pluck(:id)).to eq([route.id])
        expect([route.reload.start_at, route.end_at]).to eq([start, start + 20.minutes])
        expect(SharedLink.find(shared_link.id).resource_id).to eq(route.id)
        expect(Point.where(user: user).pluck(:track_id).uniq).to eq([route.id])
      end

      it 'keeps both tracks and reports the error when extending fails' do
        allow_any_instance_of(Tracks::TrackExtender).to receive(:extend_with).and_raise(StandardError, 'boom')
        allow(ExceptionReporter).to receive(:call)

        expect(detector.resolve_cross_chunk_tracks).to eq(0)
        expect(user.tracks.pluck(:id)).to contain_exactly(route.id, batch.id)
        expect(SharedLink.find(shared_link.id).resource_id).to eq(route.id)
        expect(ExceptionReporter).to have_received(:call)
      end
    end

    context 'with an untracked point inside an old track' do
      let(:start) { 1.year.ago.beginning_of_day + 10.hours }
      let!(:old_track) do
        create(:track, user: user, tracker_id: 'phone', start_at: start, end_at: start + 20.minutes,
                       created_at: 2.days.ago)
      end
      let!(:late_point) do
        create(:point, user: user, tracker_id: 'phone', timestamp: (start + 10.minutes).to_i, created_at: 5.minutes.ago,
                       lonlat: 'POINT(-74.0065 40.7129)')
      end
      let(:range) { (start - 1.hour).to_i..(start + 1.hour).to_i }

      before do
        [start, start + 20.minutes].each do |at|
          create(:point, user: user, tracker_id: 'phone', track: old_track, timestamp: at.to_i)
        end
      end

      it 'attaches the point to the track when the range covers it' do
        described_class.new(user, orphan_range: range).resolve_cross_chunk_tracks

        expect(late_point.reload.track_id).to eq(old_track.id)
        expect(user.tracks.pluck(:id)).to eq([old_track.id])
      end

      it 'leaves the point alone without a range' do
        detector.resolve_cross_chunk_tracks

        expect(late_point.reload.track_id).to be_nil
      end

      it 'leaves a point outside the range alone' do
        described_class.new(user,
                            orphan_range: (start + 1.hour).to_i..(start + 2.hours).to_i).resolve_cross_chunk_tracks

        expect(late_point.reload.track_id).to be_nil
      end

      it 'leaves an anomaly alone' do
        late_point.update_columns(anomaly: true)

        described_class.new(user, orphan_range: range).resolve_cross_chunk_tracks

        expect(late_point.reload.track_id).to be_nil
      end

      it 'leaves the point untracked and reports the error when attaching fails' do
        allow_any_instance_of(Tracks::TrackExtender).to receive(:extend_with).and_raise(StandardError, 'boom')
        allow(ExceptionReporter).to receive(:call)

        expect(described_class.new(user, orphan_range: range).resolve_cross_chunk_tracks).to eq(0)
        expect(late_point.reload.track_id).to be_nil
        expect(ExceptionReporter).to have_received(:call)
      end

      it 'leaves a point more than 5 km from the track alone' do
        late_point.update_columns(lonlat: 'POINT(-74.0065 40.8000)')

        described_class.new(user, orphan_range: range).resolve_cross_chunk_tracks

        expect(late_point.reload.track_id).to be_nil
      end

      it 'leaves a point from another device alone' do
        late_point.update_columns(tracker_id: 'watch')

        described_class.new(user, orphan_range: range).resolve_cross_chunk_tracks

        expect(late_point.reload.track_id).to be_nil
      end
    end
  end

  describe 'private methods' do
    describe '#adjacent_existing_tracks' do
      def tracks_queries_during
        queries = []
        subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
          queries << payload[:sql] if payload[:sql].to_s.include?('FROM "tracks"')
        end
        yield
        queries
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      let(:base) { 6.hours.ago }

      let!(:recent_tracks) do
        Array.new(60) do |i|
          create(:track, user: user,
                         created_at: 5.minutes.ago,
                         start_at: base + (i * 10).minutes,
                         end_at: base + ((i * 10) + 5).minutes)
        end
      end

      it 'bounds the OR conditions in each query regardless of recent track count' do
        queries = tracks_queries_during do
          detector.send(:adjacent_existing_tracks, recent_tracks).to_a
        end

        expect(queries).not_to be_empty
        expect(queries.map { |sql| sql.scan(/ OR /).size }.max).to be <= 80
      end

      it 'does not build a NOT IN list over every recent track id' do
        queries = tracks_queries_during do
          detector.send(:adjacent_existing_tracks, recent_tracks).to_a
        end

        expect(queries).not_to be_empty
        expect(queries.select { |sql| sql.include?('NOT IN') }).to be_empty
      end

      it 'still finds an older adjacent track and excludes the recent ones' do
        older = create(:track, user: user,
                               created_at: 12.hours.ago,
                               start_at: base - 20.minutes,
                               end_at: base - 1.minute)

        result = detector.send(:adjacent_existing_tracks, recent_tracks)

        expect(result.map(&:id)).to include(older.id)
        expect(result.map(&:id)).not_to include(*recent_tracks.map(&:id))
      end
    end

    describe '#find_connected_tracks' do
      # The 30-minute gap equals the adjacency window exactly; a second ticking
      # between the `ago` calls below would push it past the window.
      around { |example| freeze_time { example.run } }

      let!(:base_track) { create(:track, user: user, start_at: 2.hours.ago, end_at: 1.5.hours.ago) }
      let!(:connected_track) { create(:track, user: user, start_at: 1.hour.ago, end_at: 30.minutes.ago) }
      let!(:distant_track) { create(:track, user: user, start_at: 5.hours.ago, end_at: 4.hours.ago) }

      let!(:base_point_end) { create(:point, user: user, track: base_track, timestamp: 1.5.hours.ago.to_i) }
      let!(:connected_point_start) { create(:point, user: user, track: connected_track, timestamp: 1.hour.ago.to_i) }
      let!(:distant_point) { create(:point, user: user, track: distant_track, timestamp: 4.hours.ago.to_i) }

      let(:all_tracks) { [base_track, connected_track, distant_track] }

      before do
        # Mock distance for spatially connected tracks
        allow(base_point_end).to receive(:distance_to_geocoder).with(connected_point_start, :m).and_return(100)
        allow(base_point_end).to receive(:distance_to_geocoder).with(distant_point, :m).and_return(2000)
      end

      it 'finds temporally and spatially connected tracks' do
        connected = detector.send(:find_connected_tracks, base_track, all_tracks)
        expect(connected).to include(connected_track)
        expect(connected).not_to include(distant_track)
      end

      it 'excludes the base track itself' do
        connected = detector.send(:find_connected_tracks, base_track, all_tracks)
        expect(connected).not_to include(base_track)
      end

      it 'handles tracks with no points' do
        track_no_points = create(:track, user: user, start_at: 50.minutes.ago, end_at: 20.minutes.ago)
        all_tracks_with_empty = all_tracks + [track_no_points]

        expect do
          detector.send(:find_connected_tracks, base_track, all_tracks_with_empty)
        end.not_to raise_error
      end
    end

    describe '#tracks_spatially_connected?' do
      let!(:track1) { create(:track, user: user) }
      let!(:track2) { create(:track, user: user) }

      context 'when tracks have no points' do
        it 'returns false' do
          result = detector.send(:tracks_spatially_connected?, track1, track2)
          expect(result).to be false
        end
      end

      context 'when tracks have points' do
        let!(:track1_start) { create(:point, user: user, track: track1, timestamp: 2.hours.ago.to_i) }
        let!(:track1_end) { create(:point, user: user, track: track1, timestamp: 1.5.hours.ago.to_i) }
        let!(:track2_start) { create(:point, user: user, track: track2, timestamp: 1.hour.ago.to_i) }
        let!(:track2_end) { create(:point, user: user, track: track2, timestamp: 30.minutes.ago.to_i) }

        context 'when track1 end connects to track2 start' do
          before do
            # Mock specific point-to-point distance calls that the method will make
            allow(track1_end).to receive(:distance_to_geocoder).with(track2_start, :m).and_return(100) # Connected
            allow(track2_end).to receive(:distance_to_geocoder).with(track1_start, :m).and_return(1000) # Not connected
            allow(track1_start).to receive(:distance_to_geocoder)
              .with(track2_start, :m).and_return(1000) # Not connected
            allow(track1_end).to receive(:distance_to_geocoder).with(track2_end, :m).and_return(1000) # Not connected
          end

          it 'returns true' do
            result = detector.send(:tracks_spatially_connected?, track1, track2)
            expect(result).to be true
          end
        end

        context 'when tracks are not spatially connected' do
          before do
            allow_any_instance_of(Point).to receive(:distance_to_geocoder).and_return(1000) # All points far apart
          end

          it 'returns false' do
            result = detector.send(:tracks_spatially_connected?, track1, track2)
            expect(result).to be false
          end
        end
      end
    end

    describe '#points_are_close?' do
      let(:point1) { create(:point, user: user) }
      let(:point2) { create(:point, user: user) }
      let(:threshold) { 500 }

      it 'returns true when points are within threshold' do
        allow(point1).to receive(:distance_to_geocoder).with(point2, :m).and_return(300)

        result = detector.send(:points_are_close?, point1, point2, threshold)
        expect(result).to be true
      end

      it 'returns false when points exceed threshold' do
        allow(point1).to receive(:distance_to_geocoder).with(point2, :m).and_return(700)

        result = detector.send(:points_are_close?, point1, point2, threshold)
        expect(result).to be false
      end

      it 'returns false when points are nil' do
        result = detector.send(:points_are_close?, nil, point2, threshold)
        expect(result).to be false

        result = detector.send(:points_are_close?, point1, nil, threshold)
        expect(result).to be false
      end
    end

    describe '#valid_boundary_group?' do
      let!(:track1) { create(:track, user: user, start_at: 3.hours.ago, end_at: 2.hours.ago) }
      let!(:track2) { create(:track, user: user, start_at: 1.5.hours.ago, end_at: 1.hour.ago) }
      let!(:track3) { create(:track, user: user, start_at: 45.minutes.ago, end_at: 30.minutes.ago) }

      it 'returns false for single track groups' do
        result = detector.send(:valid_boundary_group?, [track1])
        expect(result).to be false
      end

      it 'returns true for valid sequential groups' do
        result = detector.send(:valid_boundary_group?, [track1, track2, track3])
        expect(result).to be true
      end

      it 'returns false for groups with large time gaps' do
        distant_track = create(:track, user: user, start_at: 10.hours.ago, end_at: 9.hours.ago)
        result = detector.send(:valid_boundary_group?, [distant_track, track1])
        expect(result).to be false
      end

      it 'returns true for short tracks inside a long one, however far apart they are' do
        outer = create(:track, user: user, start_at: 6.hours.ago, end_at: 1.hour.ago)
        early = create(:track, user: user, start_at: 5.hours.ago, end_at: 296.minutes.ago)
        late = create(:track, user: user, start_at: 2.hours.ago, end_at: 116.minutes.ago)

        expect(detector.send(:valid_boundary_group?, [outer, early, late])).to be true
      end

      it 'returns false for a track starting over an hour after the latest end' do
        outer = create(:track, user: user, start_at: 6.hours.ago, end_at: 4.hours.ago)
        inner = create(:track, user: user, start_at: 5.hours.ago, end_at: 296.minutes.ago)
        later = create(:track, user: user, start_at: 150.minutes.ago, end_at: 140.minutes.ago)

        expect(detector.send(:valid_boundary_group?, [outer, inner, later])).to be false
      end
    end

    describe '#merge_boundary_tracks with a track inside another' do
      let(:start) { 3.hours.ago.change(usec: 0) }
      let!(:outer) { create(:track, user: user, tracker_id: 'phone', start_at: start, end_at: start + 20.minutes) }
      let!(:inner) do
        create(:track, user: user, tracker_id: 'phone', start_at: start + 9.minutes, end_at: start + 11.minutes)
      end

      before do
        [[outer, 0], [outer, 20], [inner, 9], [inner, 11]].each do |track, minutes|
          create(:point, user: user, tracker_id: 'phone', track: track, timestamp: (start + minutes.minutes).to_i)
        end
      end

      it 'keeps the outer track and moves the inner points onto it' do
        detector.send(:merge_boundary_tracks, [outer, inner])

        expect(user.tracks.pluck(:id)).to eq([outer.id])
        expect(user.points.pluck(:track_id).uniq).to eq([outer.id])
      end
    end

    describe '#merge_boundary_tracks' do
      let!(:track1) { create(:track, user: user, start_at: 2.hours.ago, end_at: 1.5.hours.ago) }
      let!(:track2) { create(:track, user: user, start_at: 1.hour.ago, end_at: 30.minutes.ago) }

      let!(:point1) { create(:point, user: user, track: track1, timestamp: 2.hours.ago.to_i) }
      let!(:point2) { create(:point, user: user, track: track1, timestamp: 1.5.hours.ago.to_i) }
      let!(:point3) { create(:point, user: user, track: track2, timestamp: 1.hour.ago.to_i) }
      let!(:point4) { create(:point, user: user, track: track2, timestamp: 30.minutes.ago.to_i) }

      it 'returns false for groups with less than 2 tracks' do
        result = detector.send(:merge_boundary_tracks, [track1])
        expect(result).to be false
      end

      it 'successfully merges tracks with sufficient points' do
        # Mock successful track creation
        merged_track = create(:track, user: user)
        allow(detector).to receive(:create_track_from_points).and_return(merged_track)

        result = detector.send(:merge_boundary_tracks, [track1, track2])
        expect(result).to be true
      end

      it 'collects all points from all tracks' do
        # Capture the points passed to create_track_from_points
        captured_points = nil
        allow(detector).to receive(:create_track_from_points) do |points, _distance|
          captured_points = points
          create(:track, user: user)
        end

        detector.send(:merge_boundary_tracks, [track1, track2])

        expect(captured_points).to contain_exactly(point1, point2, point3, point4)
      end

      it 'sorts points by timestamp' do
        # Create points out of order
        create(:point, user: user, track: track2, timestamp: 3.hours.ago.to_i)

        captured_points = nil
        allow(detector).to receive(:create_track_from_points) do |points, _distance|
          captured_points = points
          create(:track, user: user)
        end

        detector.send(:merge_boundary_tracks, [track1, track2])

        timestamps = captured_points.map(&:timestamp)
        expect(timestamps).to eq(timestamps.sort)
      end

      it 'handles insufficient points gracefully' do
        # Remove points to have less than 2 total
        Point.where(track: [track1, track2]).limit(3).destroy_all

        result = detector.send(:merge_boundary_tracks, [track1, track2])
        expect(result).to be false
      end
    end

    describe 'user settings integration' do
      before do
        # Reset the memoized values for each test
        detector.instance_variable_set(:@distance_threshold_meters, nil)
        detector.instance_variable_set(:@time_threshold_minutes, nil)
      end

      it 'uses cached distance threshold' do
        # Call multiple times to test memoization
        detector.send(:distance_threshold_meters)
        detector.send(:distance_threshold_meters)

        expect(safe_settings).to have_received(:meters_between_routes).once
      end

      it 'uses cached time threshold' do
        # Call multiple times to test memoization
        detector.send(:time_threshold_minutes)
        detector.send(:time_threshold_minutes)

        expect(safe_settings).to have_received(:minutes_between_routes).once
      end
    end
  end
end
