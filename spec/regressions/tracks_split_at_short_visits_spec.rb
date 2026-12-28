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

    it 'can recover one arrival point after a workday longer than the realtime lookback' do
      rows = stop_rows(480).reject { |minute, _| minute.between?(31, 509) && (minute % 5).positive? }
      feed = rows.map.with_index do |(minute, lon), index|
        point = create_stop_point(user, minute, lon)
        if index == 29 || index == rows.size - 1
          travel_to(Time.zone.at(point.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
        end
        point
      end

      expect(feed.first.reload.track_id).to be_present
      expect(feed[30].reload.track_id).to eq(feed.first.track_id)
      expect(feed[31..-32].map { |point| point.reload.track_id }).to all(be_nil)
      expect(feed.last.reload.track_id).to be_present
      expect(feed.last.track_id).not_to eq(feed.first.track_id)
    end

    context 'when the stop lasts exactly five minutes' do
      def record_stop(batch_size: 4)
        (-600..900).step(30).each_slice(batch_size).flat_map do |batch|
          points = batch.map do |second|
            north = second.clamp(-600, 0) + [second - 300, 0].max
            create(:point, user:, tracker_id: 'synthetic-stop', timestamp: start_timestamp + 600 + second,
                           lonlat: "POINT(-140 #{-40 + north / 111_320.0})",
                           velocity: second.between?(0, 300) ? 0 : 1, accuracy: 5, anomaly: false)
          end
          yield points.last if block_given?
          points
        end
      end

      def expected_journeys(feed)
        [feed.first(21).map(&:id), feed.last(21).map(&:id)]
      end

      def generated_journeys
        user.tracks.order(:start_at).map { |track| track.points.order(:timestamp).ids }
      end

      it 'keeps both walking legs up to the stop in SQL and bulk generation' do
        feed = record_stop
        segments = Track.segment_points_in_sql(user.id, feed.first.timestamp, feed.last.timestamp, 30)
        expect(segments.pluck(:point_ids)).to eq(expected_journeys(feed))

        process_bulk(user, feed)
        expect(generated_journeys).to eq(expected_journeys(feed))
      end

      it 'attaches a single arrival fix stranded between a tracked batch and the stop' do
        feed = record_stop(batch_size: 10) do |last|
          travel_to(Time.zone.at(last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
        end
        expect(feed[20].reload.track_id).to eq(feed.first.reload.track_id)
        expect(feed[21..29].map { |point| point.reload.track_id }).to all(be_nil)
      end

      it 'leaves a previously shared arrival track unchanged' do
        shared = nil
        feed = record_stop(batch_size: 10) do |last|
          travel_to(Time.zone.at(last.timestamp)) do
            Tracks::IncrementalGenerator.new(user).call
            next unless last.timestamp == start_timestamp + 570

            shared = last.reload.track
            create(:shared_link, user:, resource_type: :track, resource_id: shared.id)
          end
        end

        expect(shared.reload.points.order(:timestamp).ids).to eq(feed.first(20).map(&:id))
        expect(feed[20].reload.track_id).to be_nil
      end

      it 'keeps the same walking legs when the phone reports in batches' do
        feed = record_stop do |last|
          travel_to(Time.zone.at(last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
        end
        expect(generated_journeys).to eq(expected_journeys(feed))
      end
    end

    it 'releases an initial stationary track as soon as the stop is recognised, even without a departure' do
      feed = (0..3).map { |i| create_stop_point(user, i, -140 + (i.even? ? -0.00002 : 0.00002)) }
      travel_to(Time.zone.at(feed.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      expect(user.tracks.count).to eq(1)

      feed.concat((4..10).map { |i| create_stop_point(user, i, -140) })
      travel_to(Time.zone.at(feed.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      expect(user.tracks).to be_empty
      expect(user.points.where(track_id: nil).count).to eq(feed.size)

      # By the time the walk starts, the provisional track is outside the six-hour window.
      (15..480).step(5) { |i| create_stop_point(user, i, -140) }
      walk = (1..10).map { |i| create_stop_point(user, 480 + i, -140 + i * 0.0015) }
      travel_to(Time.zone.at(walk.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      expect(user.tracks.sole.points.order(:timestamp).ids).to end_with(*walk.map(&:id))
    end

    context 'when a provisional track includes a stationary presence report' do
      let(:initial) do
        [create_stop_point(user, 0, -140),
         create(:point, user:, tracker_id: 'synthetic-short-visit', timestamp: start_timestamp + 120,
                        lonlat: 'POINT(-140.00001 -40)', motion_data: { 'action' => 'stationary_presence' }),
         create_stop_point(user, 3, -140.00002)]
      end

      before do
        travel_to(Time.zone.at(initial.last.timestamp + 45)) do
          Tracks::IncrementalGenerator.new(user).call(incoming_ids: initial.map(&:id))
        end
        expect(user.tracks.sole.points.order(:timestamp).ids).to eq(initial.map(&:id))
        [4, 6, 8].each { |minute| create_stop_point(user, minute, -140) }
      end

      %i[realtime daily].each do |mode|
        it "keeps every report and builds the next walk during #{mode} generation" do
          walk = (50..52).map { |i| create_stop_point(user, i, -140 + i * 0.002) }
          original_ids = user.points.ids
          travel_to(Time.zone.at(walk.last.timestamp) + (mode == :daily ? 10.hours : 45.seconds)) do
            if mode == :daily
              perform_enqueued_jobs(only: [Tracks::TimeChunkProcessorJob, Tracks::BoundaryResolverJob]) do
                Tracks::ParallelGenerator.new(user, start_at: 36.hours.ago, end_at: Time.current,
                                                    mode: :daily, untracked_only: true).call
              end
            else
              Tracks::IncrementalGenerator.new(user).call(incoming_ids: walk.map(&:id))
            end
          end

          expect(user.points.ids).to match_array(original_ids)
          expect(user.tracks.sole.points.order(:timestamp).ids).to eq(walk.map(&:id))
        end
      end
    end

    it 'continues generating journeys if a provisional track cannot be removed' do
      (0..3).each { |i| create_stop_point(user, i, -140) }
      travel_to(Time.zone.at(start_timestamp + 180)) { Tracks::IncrementalGenerator.new(user).call }
      original = user.tracks.sole
      error = ActiveRecord::RecordNotDestroyed.new
      allow_any_instance_of(Track).to receive(:destroy!).and_raise(error)
      allow(ExceptionReporter).to receive(:call)

      (4..10).each { |i| create_stop_point(user, i, -140) }
      walk = (50..52).map { |i| create_stop_point(user, i, -140 + i * 0.002) }
      travel_to(Time.zone.at(walk.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }

      message = "Failed to release provisional track #{original.id}"
      expect(ExceptionReporter).to have_received(:call).with(error, message).at_least(:once)
      expect(user.tracks.order(:start_at).last.points.order(:timestamp).ids).to eq(walk.map(&:id))
    end

    it 'keeps the track id and removes the dwell tail without waiting for departure' do
      rows = stop_rows(15).first(46)
      early = rows.take(34).map { |minute, lon| create_stop_point(user, minute, lon) }
      travel_to(Time.zone.at(early.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      track = user.tracks.sole
      expect(track.points.count).to eq(34)

      rest = rows.drop(34).map { |minute, lon| create_stop_point(user, minute, lon) }
      travel_to(Time.zone.at(rest.last.timestamp)) do
        Tracks::IncrementalGenerator.new(user).call
        expect { Tracks::IncrementalGenerator.new(user).call }.not_to(change { track.reload.lock_version })
      end

      expect(track.reload.points.order(:timestamp).ids).to eq(early.first(31).map(&:id))
      expect(track.end_at.to_i).to eq(early[30].timestamp)
      expect(track.duration).to eq(1800)
      expect(track.original_path.num_points).to eq(31)
      expect(user.points.count).to eq(46)
    end

    it 'ends the retained path at the last route point before a presence report' do
      arrival = (0..1).map { |i| create_stop_point(user, i, -140 + i * 0.002) }
      presence = create(:point, user:, tracker_id: 'synthetic-short-visit', timestamp: start_timestamp + 120,
                                lonlat: 'POINT(-139.998 -40)', motion_data: { 'action' => 'stationary_presence' })
      tail = create_stop_point(user, 3, -139.998)
      travel_to(Time.zone.at(tail.timestamp + 45)) do
        Tracks::IncrementalGenerator.new(user).call(incoming_ids: [presence.id, tail.id])
        track = user.tracks.sole
        expect(presence.reload.track_id).to eq(track.id)

        Tracks::StopReconciler.new(user, start_timestamp, tail.timestamp).call(Set[tail.id])

        expect(track.reload.points.order(:timestamp).ids).to eq(arrival.map(&:id))
        expect(track.end_at.to_i).to eq(arrival.last.timestamp)
        expect(presence.reload.track_id).to be_nil
      end
    end

    it 'restores an unassigned departure fix before the first tracked batch' do
      feed = stop_rows(10).map { |minute, lon| create_stop_point(user, minute, lon) }
      process_bulk(user, feed)
      departure = feed[40].reload.track
      feed[40].update_column(:track_id, nil)
      departure.update!(start_at: Time.zone.at(feed[41].timestamp))

      travel_to(Time.zone.at(feed.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }

      expect(departure.reload.points.order(:timestamp).ids).to eq(feed.drop(40).map(&:id))
      expect(departure.start_at.to_i).to eq(feed[40].timestamp)
    end

    it 'keeps a fresh final report even if the device goes silent immediately afterwards' do
      feed = (0..1).map { |i| create_stop_point(user, i, -140 + i * 0.002) }
      travel_to(Time.zone.at(feed.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      last = create_stop_point(user, 2, -139.996)
      travel_to(Time.zone.at(last.timestamp + 45)) { Tracks::RealtimeGenerationJob.perform_now(user.id, [last.id]) }

      expect(user.tracks.sole.points.order(:timestamp).ids).to eq(feed.map(&:id) + [last.id])
    end

    [0, 10].each do |minute|
      it "keeps a lone phone fix at minute #{minute} separate across a watch handoff on daily retries" do
        start = Time.zone.at(start_timestamp)
        phone_minutes = minute.zero? ? [9, 10] : [0, 1]
        travel_to(start + 10.minutes) do
          { 'phone' => phone_minutes, 'watch' => [3, 7] }.each do |tracker_id, minutes|
            track = create(:track, user:, tracker_id:, start_at: start + minutes.first.minutes,
                                   end_at: start + minutes.last.minutes)
            minutes.each do |i|
              create(:point, user:, track:, tracker_id:, timestamp: start_timestamp + i * 60,
                             lonlat: "POINT(#{-140 + i * 0.002} -40)")
            end
          end
        end
        orphan = create(:point, user:, tracker_id: 'phone', timestamp: start_timestamp + minute * 60,
                                lonlat: "POINT(#{-140 + minute * 0.002} -40)")
        user.update_column(:points_count, user.points.count)
        allow(User).to receive(:active_or_trial).and_return(User.where(id: user.id))
        original = user.tracks.order(:id).pluck(:id, :start_at, :end_at)

        travel_to(start + 10.hours) do
          2.times do
            perform_enqueued_jobs(only: [Tracks::ParallelGeneratorJob, Tracks::TimeChunkProcessorJob,
                                         Tracks::BoundaryResolverJob]) { Tracks::DailyGenerationJob.perform_now }
            expect(orphan.reload.track_id).to be_nil
            expect(user.tracks.order(:id).pluck(:id, :start_at, :end_at)).to eq(original)
          end
        end
      end
    end

    it 'repairs an older missing arrival in the daily pass and leaves the next track intact' do
      feed = stop_rows(10).map { |minute, lon| create_stop_point(user, minute, lon) }
      process_bulk(user, feed)
      arrival = feed.first.reload.track
      departure = feed.last.reload.track
      feed[30].update_column(:track_id, nil)
      arrival.update!(end_at: Time.zone.at(feed[29].timestamp))
      user.update_column(:points_count, feed.size)
      allow(User).to receive(:active_or_trial).and_return(User.where(id: user.id))

      travel_to(Time.zone.at(feed.last.timestamp) + 10.hours) do
        2.times do
          perform_enqueued_jobs(only: [Tracks::ParallelGeneratorJob, Tracks::TimeChunkProcessorJob]) do
            Tracks::DailyGenerationJob.perform_now
          end
          expect(feed[30].reload.track_id).to eq(arrival.id)
          expect(departure.reload.points.order(:timestamp).ids).to eq(feed.drop(40).map(&:id))
          expect(user.tracks.count).to eq(2)
        end
      end
    end

    it 'keeps the previous journey in the daily window after a weekend at rest' do
      arrival = (0..5).map { |i| create_stop_point(user, i, -140 + i * 0.002) }
      travel_to(Time.zone.at(arrival.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      missing = (6..7).map { |i| create_stop_point(user, i, -140 + i * 0.002) }
      departure = (3600..3604).map { |i| create_stop_point(user, i, -139.9 + (i - 3600) * 0.002) }
      user.update_column(:points_count, user.points.count)
      allow(User).to receive(:active_or_trial).and_return(User.where(id: user.id))

      travel_to(Time.zone.at(departure.last.timestamp)) do
        Tracks::IncrementalGenerator.new(user).call
        expect(missing.map { |point| point.reload.track_id }).to all(be_nil)
        perform_enqueued_jobs(only: [Tracks::ParallelGeneratorJob, Tracks::TimeChunkProcessorJob]) do
          Tracks::DailyGenerationJob.perform_now
        end
        expect(missing.map { |point| point.reload.track_id }).to all(be_present)
        expect(departure.last.reload.track.points.count).to eq(departure.size)
      end
    end

    it 'does not promote the end of a stay cut by the left edge of the daily window' do
      feed = stop_rows(180).map { |minute, lon| create_stop_point(user, minute, lon) }
      process_bulk(user, feed)
      expected = user.points.order(:timestamp).pluck(:track_id)

      travel_to(Time.zone.at(feed[207].timestamp) + 24.hours) do
        perform_enqueued_jobs(only: Tracks::TimeChunkProcessorJob) do
          Tracks::ParallelGenerator.new(user, start_at: 24.hours.ago, end_at: Time.current,
                                              mode: :daily, untracked_only: true).call
        end
      end
      expect(user.points.order(:timestamp).pluck(:track_id)).to eq(expected)
    end

    it 'keeps the complete turn inside the visit radius through successive realtime batches' do
      path = (0..20).map { |i| [150 - i * 10, 10] } +
             [[-50, 0]] + (0..20).map { |i| [-50 + i * 10, -10] }
      feed = path.each_with_index.each_slice(4).flat_map do |batch|
        points = batch.map do |(x, y), i|
          create(:point, user:, timestamp: start_timestamp + i * 30, tracker_id: 'synthetic-turn',
                         lonlat: "POINT(#{-140 + x / 111_320.0} #{y / 111_320.0})", velocity: 0, anomaly: false)
        end
        travel_to(Time.zone.at(points.last.timestamp + 45)) do
          Tracks::RealtimeGenerationJob.perform_now(user.id, points.map(&:id))
        end
        points
      end

      track = user.tracks.sole
      expect(track.points.order(:timestamp).ids).to eq(feed.map(&:id))
      expect(track.original_path.num_points).to eq(feed.size)
    end

    it 'attaches a final fix before a route gap without crossing it' do
      feed = (0..1).map { |i| create_stop_point(user, i, -140 + i * 0.002) }
      travel_to(Time.zone.at(feed[1].timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      feed << create_stop_point(user, 2, -139.996)
      following = create_stop_point(user, 40, -139.9)
      travel_to(Time.zone.at(following.timestamp)) { Tracks::IncrementalGenerator.new(user).call }

      expect(user.tracks.sole.points.order(:timestamp).ids).to eq(feed.map(&:id))
      expect(following.reload.track_id).to be_nil
    end

    it 'keeps repeated fixes on a short pause when the journey continues' do
      feed = (0..1).map { |i| create_stop_point(user, i, -140) }
      travel_to(Time.zone.at(feed.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }

      feed.concat((2..3).map { |i| create_stop_point(user, i, -139.998) })
      travel_to(Time.zone.at(feed.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      expect(user.tracks.sole.points.order(:timestamp).ids).to eq(feed.map(&:id))

      feed.concat((4..5).map { |i| create_stop_point(user, i, -139.996) })
      travel_to(Time.zone.at(feed.last.timestamp)) { Tracks::IncrementalGenerator.new(user).call }
      expect(user.tracks.sole.points.order(:timestamp).ids).to eq(feed.map(&:id))
    end

    context 'with a short walk inside one visit' do
      def report_walk(batch_size, activity:)
        rows = Array.new(12, -30) + (-30..30).step(10).to_a + Array.new(12, 30)
        rows.each_with_index.each_slice(batch_size).flat_map do |batch|
          points = batch.map do |east, index|
            walking = index.between?(12, 18)
            create(:point, user:, tracker_id: 'inside-stay', timestamp: start_timestamp + index * 30,
                           lonlat: "POINT(#{-140 + east / 111_320.0} 0)", anomaly: false, accuracy: 5,
                           velocity: walking ? 0.6 : 0,
                           course: activity ? nil : 90, course_accuracy: activity ? nil : 30,
                           motion_data: activity && walking ? { 'motion' => ['walking'] } : {})
          end
          travel_to(Time.zone.at(points.last.timestamp) + 45.seconds) do
            Tracks::RealtimeGenerationJob.perform_now(user.id, points.map(&:id))
          end
          points
        end
      end

      [1, 10, 50].each do |batch_size|
        it "matches SQL and bulk generation with batches of #{batch_size}" do
          feed = report_walk(batch_size, activity: batch_size == 10)
          expected = feed[12..18].map(&:id)
          sql = Track.segment_points_in_sql(user.id, start_timestamp, feed.last.timestamp, 30)
          expect(sql.map { |segment| segment[:point_ids] }).to eq([expected])
          track = user.tracks.sole
          expect(track.points.order(:timestamp).ids).to eq(expected)
          travel_to(Time.zone.at(feed.last.timestamp) + 1.minute) do
            expect { Tracks::IncrementalGenerator.new(user).call }.not_to(change { track.reload.lock_version })
          end

          track.destroy!
          process_bulk(user, feed)
          expect(user.tracks.sole.points.order(:timestamp).ids).to eq(expected)
        end
      end
    end

    it 'rejoins older provisional fragments when later evidence rules out the stop' do
      feed = (0..9).map { |i| create_stop_point(user, i, -140 + i * 0.0015) }
      tracks = feed.each_slice(5).map do |points|
        track = create(:track, user:, tracker_id: points.first.tracker_id,
                               start_at: Time.zone.at(points.first.timestamp),
                               end_at: Time.zone.at(points.last.timestamp),
                               created_at: Time.zone.at(points.last.timestamp))
        user.points.where(id: points.map(&:id)).update_all(track_id: track.id)
        track
      end
      allow(User).to receive(:active_or_trial).and_return(User.where(id: user.id))

      travel_to(Time.zone.at(feed.last.timestamp) + 10.hours) do
        perform_enqueued_jobs(only: [Tracks::ParallelGeneratorJob, Tracks::TimeChunkProcessorJob,
                                     Tracks::BoundaryResolverJob]) { Tracks::DailyGenerationJob.perform_now }
        expect(user.tracks.sole.id).to eq(tracks.first.id)
        expect(tracks.first.reload.points.order(:timestamp).ids).to eq(feed.map(&:id))
      end
    end

    it 'repairs an interior stop after the realtime window even when every point has an owner' do
      feed = stop_rows(10).map { |minute, lon| create_stop_point(user, minute, lon) }
      arrival = create(:track, user:, tracker_id: feed.first.tracker_id,
                               start_at: Time.zone.at(feed.first.timestamp), end_at: Time.zone.at(feed.last.timestamp))
      user.points.update_all(track_id: arrival.id)
      allow(User).to receive(:active_or_trial).and_return(User.where(id: user.id))

      travel_to(Time.zone.at(feed.last.timestamp) + 10.hours) do
        2.times do
          perform_enqueued_jobs(only: [Tracks::ParallelGeneratorJob, Tracks::TimeChunkProcessorJob]) do
            Tracks::DailyGenerationJob.perform_now
          end
          expect(user.tracks.count).to eq(2)
          expect(arrival.reload.points.order(:timestamp).ids).to eq(feed.first(31).map(&:id))
          expect(user.tracks.order(:start_at).last.points.order(:timestamp).ids).to eq(feed.drop(40).map(&:id))
        end
      end
    end

    it 'splits an already assigned journey at an interior stop in one pass and keeps the arrival id' do
      feed = stop_rows(10).map { |minute, lon| create_stop_point(user, minute, lon) }
      arrival = create(:track, user:, tracker_id: feed.first.tracker_id,
                               start_at: Time.zone.at(feed.first.timestamp), end_at: Time.zone.at(feed.last.timestamp))
      user.points.update_all(track_id: arrival.id)

      travel_to(Time.zone.at(feed.last.timestamp) + 45.seconds) do
        Tracks::IncrementalGenerator.new(user).call
        expect(arrival.reload.points.order(:timestamp).ids).to eq(feed.first(31).map(&:id))
        expect(user.tracks.order(:start_at).last.points.order(:timestamp).ids).to eq(feed.drop(40).map(&:id))
        expect(user.tracks.count).to eq(2)
        expect { Tracks::IncrementalGenerator.new(user).call }.not_to(change do
          user.tracks.order(:id).pluck(:id, :lock_version)
        end)
      end
    end

    context 'when the recording starts and ends at rest' do
      # Two rests of ten minutes with a walk and one slow step in between.
      let(:rest) { Array.new(20, [0, 0]) }
      let(:walk) { [-75, -55, -35, -15, -5, 15, 35, 55].map { |north| [north, 1] } }

      def report_crossing(batch_size)
        (rest + walk + rest).each_with_index.each_slice(batch_size).flat_map do |batch|
          points = batch.map do |(north, speed), index|
            create(:point, user:, tracker_id: 'synthetic-crossing', timestamp: start_timestamp + index * 30,
                           lonlat: "POINT(-140 #{-40 + north / 111_320.0})", velocity: speed,
                           accuracy: 5, anomaly: false)
          end
          travel_to(Time.zone.at(points.last.timestamp)) do
            Tracks::RealtimeGenerationJob.perform_now(user.id, points.map(&:id))
            yield points if block_given?
          end
          points
        end
      end

      def protect_track(track, protection)
        case protection
        when :shared, :revoked
          link = create(:shared_link, user:, resource_type: :track, resource_id: track.id)
          link.update!(revoked_at: Time.current) if protection == :revoked
        when :corrected
          create(:track_segment, track:, start_index: 1, end_index: 2, corrected_at: Time.current)
        when :imported
          track.points.first.update!(import_id: create(:import, user:).id)
        end
      end

      %i[shared revoked corrected imported].each do |protection|
        it "preserves a #{protection} track even when the whole path later looks stationary" do
          original = nil
          points = report_crossing(10) do |batch|
            next if original

            original = batch.first.reload.track
            protect_track(original, protection)
          end

          expect(original.reload.points.order(:timestamp).ids).to eq(points.first(10).map(&:id))
        end
      end

      context 'when stationary fixes drift within the reported accuracy' do
        let(:rest) { Array.new(20) { |i| [i.even? ? -2 : 2, 0] } }

        it 'keeps the initial scatter out of the walking track' do
          points = report_crossing(4)
          expect(user.tracks.sole.points.order(:timestamp).ids).to eq(points[20..27].map(&:id))
        end
      end

      [1, 4, 10, 24, 48].each do |size|
        it "persists only the walk with #{size} points per batch, even without another departure" do
          points = report_crossing(size)
          expected = points[20..27]
          track = user.tracks.sole

          expect(track.points.order(:timestamp).ids).to eq(expected.map(&:id))
          expect(track.end_at.to_i).to eq(expected.last.timestamp)
          expect(track.original_path.num_points).to eq(expected.size)
        end
      end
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
