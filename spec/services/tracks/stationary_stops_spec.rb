# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::StationaryStops do
  let(:latitude) { -40.0 }
  let(:meters_per_lon_degree) { 111_320 * Math.cos(latitude * Math::PI / 180) }

  def sample(minute, east_meters)
    [minute * 60, -140.0 + east_meters / meters_per_lon_degree, latitude]
  end

  describe '.radius_for' do
    it 'uses the visit radius when it is larger than the default' do
      user = create(:user, settings: { 'visit_radius_meters' => 300 })

      expect(described_class.radius_for(user)).to eq(300)
    end

    it 'never goes below the default radius' do
      user = create(:user, settings: { 'visit_radius_meters' => 30 })

      expect(described_class.radius_for(user)).to eq(100)
    end
  end

  describe '.thresholds_for' do
    def thresholds(settings)
      described_class.thresholds_for(build(:user, settings: settings))
    end

    it 'adds the visit minimum when it is shorter than the route gap' do
      expect(thresholds('minutes_between_routes' => 30, 'visit_min_duration_minutes' => 10)).to eq([1800, 600])
    end

    it 'never goes below five minutes' do
      expect(thresholds('minutes_between_routes' => 30, 'visit_min_duration_minutes' => 1)).to eq([1800, 300])
    end

    it 'keeps only the route gap when visits need longer' do
      expect(thresholds('minutes_between_routes' => 30, 'visit_min_duration_minutes' => 45)).to eq([1800])
      expect(thresholds('minutes_between_routes' => 3, 'visit_min_duration_minutes' => 1)).to eq([180])
      expect(thresholds('minutes_between_routes' => 5, 'visit_min_duration_minutes' => 1)).to eq([300])
    end
  end

  describe '.break_indexes' do
    let(:threshold_seconds) { 10 * 60 }

    it 'requires a valid speed to confirm movement after a silent visit' do
      approach = (-20..0).map { |i| sample(i, i * 110) + ['1'] }
      departure = (0..20).map { |i| sample(8 + i / 4.0, i * 15) + ['1'] }
      expect(described_class.break_indexes(approach + departure, [1800, 300])).to eq(Set[21])

      [nil, '1bad', '1e999'].each do |speed|
        departure.first[3] = speed
        expect(described_class.break_indexes(approach + departure, [1800, 300])).to include(22)
      end
    end

    it 'requires valid speeds to confirm the edges of a drifting pause' do
      approach = (-40..0).map { |i| sample(i / 4.0, i * 15) + ['1'] }
      pause = (1..18).map { |i| sample(i / 4.0, i.even? ? 8 : 0) + ['0'] }
      departure = (1..40).map { |i| sample(4.5 + i / 4.0, i * 15) + ['1'] }
      walk = approach + pause + departure
      expect(described_class.break_indexes(walk, [1800, 300])).to be_empty

      invalid = [[approach.last, '1bad'], [pause.first, ''], [pause.last, 'unknown'], [departure.first, '1bad']]
      invalid.each do |fix, speed|
        original = fix[3]
        fix[3] = speed
        expect(described_class.break_indexes(walk, [1800, 300])).not_to be_empty
        fix[3] = original
      end
    end

    [5, 15].each do |interval|
      it "keeps a full visit when GPS drifts at either edge with fixes every #{interval} seconds" do
        approach = (-600...0).step(interval).map { |t| sample(t / 60.0, t) }
        stop = (0..300).step(interval).map { |t| sample(t / 60.0, t < 15 ? 0 : 8) }
        departure = (interval..600).step(interval).map { |t| sample(5 + t / 60.0, 8 + t) }
        walk = approach + stop + departure

        [walk, walk.reverse.map { |t, lon, lat| [-t, lon, lat] }].each do |samples|
          expect(described_class.break_indexes(samples, [1800, 300])).not_to be_empty
        end
      end
    end

    it 'keeps a straight walk sampled twice a minute through a four-minute pause' do
      approach = (-20..0).map { |i| sample(i / 2.0, i * 30) + [1] }
      rest = (1..8).map { |i| sample(i / 2.0, 0) + [0] }
      departure = (1..20).map { |i| sample(4 + i / 2.0, i * 30) + [1] }

      expect(described_class.break_indexes(approach + rest + departure, [1800, 300])).to be_empty
    end

    context 'when a walk pauses just off the street without reported speed' do
      def doorstep_breaks(seconds, interval: 15, drift: 0, noise: 0)
        approach = (-600 / interval..0).map { |i| [i * interval, 0] }
        pause = Array.new(seconds / interval) { |i| [0, 15 + (i.even? ? drift : -drift)] }
        offsets = approach + [[0, 15]] + pause + approach.reverse.map { |east, _| [-east, 0] }
        random = Random.new(30)
        samples = offsets.each_with_index.map do |(east, north), i|
          x = east + random.rand(-noise..noise)
          y = north + random.rand(-noise..noise)
          [i * interval, -140 + x / meters_per_lon_degree, latitude + y / 111_320.0]
        end

        described_class.break_indexes(samples, [1800, 300])
      end

      it 'keeps walking through a pause shorter than the minimum visit' do
        [10, 15, 30].each do |interval|
          expect(doorstep_breaks(300 - interval, interval:)).to be_empty
        end
      end

      it 'distinguishes short pauses from visits when frequent fixes drift by a few metres' do
        expect(doorstep_breaks(240, interval: 5, noise: 3)).to be_empty
        expect(doorstep_breaks(300, interval: 5, noise: 3)).to include(151)
      end

      it 'preserves a full visit with noise on both the street and the stop' do
        expect(doorstep_breaks(300, interval: 20, noise: 5)).to include(38)
      end

      it 'uses the whole indoor gap when the phone only reports on entry and exit' do
        approach = (-20..0).map { |i| sample(i / 4.0, i * 15) }
        doorway = [15, -140.0, latitude + 15 / 111_320.0]
        breaks = lambda do |gap|
          departure = (0..20).map { |i| sample((15 + gap + i * 15) / 60.0, i * 15) }
          described_class.break_indexes(approach + [doorway] + departure, [1800, 300])
        end

        expect(breaks.call(255)).to be_empty
        expect(breaks.call(300)).not_to be_empty
      end

      it 'does not treat a single jump into the stop as a walking approach' do
        approach = (-16..0).map { |i| sample(i / 2.0 - 1, i * 45 - 45) }
        rest = (0..16).map { |i| sample(i / 4.0, 0) }
        departure = (1..20).map { |i| sample(4 + i / 4.0, i * 15) }

        expect(described_class.break_indexes(approach + rest + departure, [1800, 300])).to include(25)
      end

      it 'still splits the walk for a full visit, including when the fixes drift' do
        [10, 15, 30].each do |interval|
          [0, 3].each do |drift|
            expect(doorstep_breaks(300, interval:, drift:)).to include(1 + 750 / interval)
          end
        end
      end
    end

    it 'keeps the approach to a five-minute stop before a long recording gap' do
      arrival = (0..10).map { |i| sample(i, i * 50) }
      stop = (11..15).map { |i| sample(i, 500) }
      later = (75..90).map { |i| sample(i, 500) }

      breaks = described_class.break_indexes(arrival + stop + later, [1800, 300])

      expect(breaks.min).to eq(11)
      expect(breaks).to include(15, 20, 30)
    end

    it 'preserves a nine-minute rest between sparse walking legs even with position noise' do
      [[0, 0, 0, 0], [-20, 20, -20, 20], [0, 30, 0, 30]].each do |rest|
        meters = [-720, -600, -480, -360, -240, -120, *rest, 120, 240, 360, 480, 600, 720]
        samples = meters.each_with_index.map { |east, index| sample(index * 3, east) }

        expect(described_class.break_indexes(samples, [1800, 300], 300)).to include(7, 8)
      end
    end

    it 'keeps a short walk that leaves the radius between two stays out of the stop' do
      walk = [65, 130, 190, 130, 65]
      samples = (0..29).map { |minute| sample(minute, 0) } +
                walk.each_with_index.map { |meters, offset| sample(30 + offset, meters) } +
                (35..64).map { |minute| sample(minute, 0) }

      breaks = described_class.break_indexes(samples, threshold_seconds)

      expect(breaks).to include(29, 50)
      expect(breaks).not_to include(31, 32, 33)
    end

    context 'with a slow walk next to a rest reported every five minutes' do
      # 25 minutes at 17 m a minute, reported every 30 seconds, then eight hours in one place.
      let(:walk) { (0..50).map { |step| sample(step / 2.0, step * 8.5) } }
      let(:rest) { (1..96).map { |step| sample(25 + step * 5, 425) } }

      def rest_outside_tracks(samples, rest_indexes)
        (described_class.break_indexes(samples, [1800, 300]) & rest_indexes.to_set).size
      end

      it 'keeps the rest after the walk out of the track' do
        expect(rest_outside_tracks(walk + rest, 51..146)).to be >= 90
      end

      it 'keeps the rest before the walk out of the track' do
        backwards = (walk + rest).reverse.map { |timestamp, lon, lat| [505 * 60 - timestamp, lon, lat] }

        expect(rest_outside_tracks(backwards, 0..95)).to be >= 90
      end
    end

    # A track that covers half of a stop costs the stop its visit.
    it 'leaves a short stop out of the tracks when the phone reports every 15 seconds only on the move' do
      [[1, 4, 7], [4, 6], [3]].each do |reports|
        arrival = (1..60).map { |step| sample(step / 4.0, step * 21) }
        rest = reports.map { |minute| sample(15 + minute, 60 * 21) }
        departure = (1..60).map { |step| sample(23 + step / 4.0, (60 + step) * 21) }
        samples = arrival + rest + departure

        breaks = described_class.break_indexes(samples, [1800, 300])
        edges = (0...samples.size).slice_before { |index| breaks.include?(index) }.reject(&:one?)
        seconds_in_stop = edges.sum do |track|
          [[samples[track.last][0], 23 * 60].min - [samples[track.first][0], 15 * 60].max, 0].max
        end

        expect(seconds_in_stop).to be < 4 * 60, "reports at #{reports}: #{seconds_in_stop} seconds of 480 in tracks"
      end
    end

    it 'leaves a short stop with scattered readings the time its visit needs' do
      # Seven minutes with every reading 35 m to either side of the middle, but one halfway.
      arrival = (1..20).map { |step| sample(step / 2.0, -1000 + step * 48) }
      stay = (1..14).map { |step| sample(10 + step / 2.0, step.even? ? 35 : -35) }
      stay[7] = sample(14, 0)
      departure = (1..20).map { |step| sample(17 + step / 2.0, step * 50) }

      breaks = described_class.break_indexes(arrival + stay + departure, [1800, 300])
      untracked = (breaks.min..breaks.max).map { |index| (arrival + stay + departure)[index][0] }

      expect(untracked.last - untracked.first).to be >= 5 * 60
    end

    it 'reaches at most five minutes into a stop when visits need longer' do
      arrival = (0..20).map { |step| sample(step / 2.0, -1000 + step * 48) }
      # Forty meters to either side of the middle, and through the middle after 15 minutes.
      stay = (1..120).map { |step| sample(10 + step / 2.0, step.even? ? 40 : -40) }
      stay[29] = sample(25, 0)
      departure = (1..20).map { |step| sample(70 + step / 2.0, step * 50) }

      breaks = described_class.break_indexes(arrival + stay + departure, [1800])

      expect(breaks.min).to be <= arrival.size + 10
    end

    it 'does not start or end a track at a single reading thrown out of the radius' do
      # Two hours with every reading 35 m to either side of the middle, one of them 150 m off.
      stay = (0..240).map { |step| sample(step / 2.0, 35 * (step.even? ? 1 : -1)) }
      stay[120] = sample(60, 150)

      breaks = described_class.break_indexes(stay, [1800, 300])

      expect((20..240).to_a - breaks.to_a).to all(be_between(120, 121))
    end

    it 'retains a sparse stop with drifting fixes three minutes apart' do
      samples = (0..40).map { |step| sample(step * 3, step.even? ? -75 : 75) }

      expect(described_class.break_indexes(samples, [1800, 300], 200)).to include(10, 20, 30)
    end

    it 'does not promote alternating noise to a walk even at a reported walking speed' do
      offsets = (-10..-1).map { |step| step * 30 } +
                Array.new(25) { |step| step.even? ? -15 : 15 } +
                (1..10).map { |step| step * 30 }
      samples = offsets.each_with_index.map { |offset, i| sample(i / 2.0, offset) + [1] }

      expect(described_class.break_indexes(samples, [3600, 300], 100)).to include(20)
    end

    context 'when a walk stays inside the radius' do
      # Twenty minutes around a 40 m circle at about 1 m/s, without reported speed.
      let(:circle) { Array.new(41) { |i| [40 * Math.cos(i * 0.75), 40 * Math.sin(i * 0.75)] } }

      def compact_breaks(offsets, interval: 30)
        samples = offsets.each_with_index.map do |(east, north), i|
          [i * interval, -140 + east / meters_per_lon_degree, latitude + north / 111_320.0]
        end
        described_class.break_indexes(samples, [1800, 300])
      end

      it 'does not lose the walk on either side of a short pause or a turn back' do
        outward = circle.take(21)
        expect(compact_breaks(outward + [outward.last] * 4 + circle.drop(21))).to be_empty
        expect(compact_breaks(outward + outward.reverse.drop(1))).to be_empty
      end

      it 'keeps a slow lap with a missed fix and no reported speed' do
        samples = (0..18).filter_map do |i|
          next if i == 9

          angle = i * 2 * Math::PI / 18
          [i * 30 + (i > 9 ? 1 : 0), -140 + 44 * Math.cos(angle) / meters_per_lon_degree,
           latitude + 42 * Math.sin(angle) / 111_320]
        end

        expect(described_class.break_indexes(samples, [1800, 300])).to be_empty
      end

      it 'keeps the shorter walking leg after one repeated fix near the end of a recording' do
        offsets = circle.take(31) + [circle[30]] + circle.drop(31).take(9)

        expect(compact_breaks(offsets)).to be_empty
        expect(compact_breaks(offsets.reverse)).to be_empty
      end

      it 'keeps successive short legs until a full visit separates them from a sustained walk' do
        offsets = circle.take(25) + [circle[24]] + circle[25..32] + [circle[32]] * 2 + circle[33..]

        expect(compact_breaks(offsets)).to be_empty
        expect(compact_breaks(offsets.reverse)).to be_empty
      end

      it 'retains only the ten-minute stop between two walks at the same place' do
        offsets = circle.take(21) + [circle[20]] * 20 + circle.drop(21)

        expect(compact_breaks(offsets)).to eq((21..40).to_set)
      end

      it 'keeps the walk even when the recorder starts or ends at rest' do
        before = [circle.first] * 20 + circle
        after = circle + [circle.last] * 20

        expect(compact_breaks(before)).to eq((1..20).to_set)
        expect(compact_breaks(after)).to eq((41..60).to_set)
      end

      it 'recognizes a short circuit as soon as stop detection has enough history' do
        samples = Array.new(6) do |i|
          angle = i * 61.0 / 40
          [i * 61, -140 + 40 * Math.cos(angle) / meters_per_lon_degree, latitude + 40 * Math.sin(angle) / 111_320]
        end

        expect(described_class.break_indexes(samples, [1800, 300])).to be_empty
      end

      it 'distinguishes a moving phone from a stationary one with the same GPS noise' do
        [5, 10, 15, 30].each do |interval|
          random = Random.new(4003)
          noise = Array.new(1200 / interval) { [random.rand(-5..5), random.rand(-5..5)] }
          moving = noise.each_with_index.map do |(x, y), i|
            angle = interval * i / 40.0
            [x + 40 * Math.cos(angle), y + 40 * Math.sin(angle)]
          end

          expect(compact_breaks(moving, interval:)).to be_empty, "missing steps at #{interval}s cadence"
          expect(compact_breaks(noise, interval:)).to eq((1...noise.size).to_set)
        end
      end

      it 'respects the five-minute stop threshold even when smoothing frequent fixes' do
        interval = 5
        walk = Array.new(241) { |i| [40 * Math.cos(i / 8.0), 40 * Math.sin(i / 8.0)] }
        arrival = walk.take(121)
        departure = walk.drop(121)

        expect(compact_breaks(arrival + [arrival.last] * 54 + departure, interval:)).to be_empty
        expect(compact_breaks(arrival + [arrival.last] * 60 + departure, interval:)).to eq((121..180).to_set)
      end

      it 'keeps a five-minute visit with GPS jitter at every sampling window offset' do
        walk = Array.new(241) { |i| [40 * Math.cos(i / 8.0), 40 * Math.sin(i / 8.0)] }
        (120..125).each do |stop|
          east, north = walk[stop]
          arrival = walk.take(stop + 1)
          departure = walk.drop(stop + 1)
          random = Random.new(2026)
          pauses = [1, 2].map { |drift| Array.new(60) { |i| [east + (i.even? ? drift : -drift), north] } }
          pauses << Array.new(60) { [east + random.rand(-3..3), north + random.rand(-3..3)] }

          pauses.each do |pause|
            expect(compact_breaks(arrival + pause.take(59) + departure, interval: 5)).to be_empty
            expect(compact_breaks(arrival + pause + departure, interval: 5)).to eq(((stop + 1)..(stop + 60)).to_set)
          end
        end
      end

      it 'keeps sparse fixes at the edge of a five-minute visit despite a tighter cluster inside' do
        walk = Array.new(61) { |i| [40 * Math.cos(i / 2.0), 40 * Math.sin(i / 2.0)] }
        east, north = walk[30]
        random = Random.new(2026)
        pause = Array.new(15) { [east + random.rand(-3..3), north + random.rand(-3..3)] }

        expect(compact_breaks(walk.take(31) + pause.take(14) + walk.drop(31), interval: 20)).to be_empty
        expect(compact_breaks(walk.take(31) + pause + walk.drop(31), interval: 20)).to eq((31..45).to_set)
      end

      it 'does not promote a chance sequence of plausible steps inside sparse GPS scatter' do
        # Every pair is within the stop radius. Five consecutive steps
        # happen to look like a walk despite an hour of scatter.
        random = Random.new(2026)
        offsets = Array.new(60) do
          angle = random.rand * 2 * Math::PI
          radius = random.rand(0..49)
          [radius * Math.cos(angle), radius * Math.sin(angle)]
        end

        expect(compact_breaks(offsets, interval: 60)).to eq((1..59).to_set)
      end

      it 'does not use scatter before a recording gap to disqualify a later walk' do
        noise = Array.new(80) { |i| sample(i, i.even? ? -30 : 30) }
        walk = circle.map.with_index do |(east, north), i|
          [(150 * 60) + i * 30, -140 + east / meters_per_lon_degree, latitude + north / 111_320.0]
        end

        breaks = described_class.break_indexes(noise + walk, [1800, 300])

        expect(breaks).to include(1, 40, 79)
        expect(breaks.max).to be <= noise.size
      end

      it 'keeps a stationary cloud of noisy fixes out of tracks' do
        random = Random.new(4003)
        offsets = Array.new(240) { [random.rand(-30..30), random.rand(-30..30)] }

        expect(compact_breaks(offsets)).to eq((1..239).to_set)
      end
    end

    it 'takes a normal walk for movement when the stop radius is large' do
      samples = (0..90).map { |step| sample(step / 2.0, step * 40) }

      expect(described_class.break_indexes(samples, [1800, 300], 500)).to be_empty
    end

    it 'leaves a stay untouched where no journey leads to it or away from it' do
      stay = (0..40).map { |minute| sample(minute, minute.even? ? 12 : -12) }

      breaks = described_class.break_indexes(stay, threshold_seconds)

      expect(breaks).to eq((breaks.min..40).to_set)
    end

    it 'joins the parts of a stay whose readings scatter within the radius' do
      pattern = [0, 1, -1, 0.5, -0.5, 1, -1]
      samples = (0..40).map { |index| sample(index * 5, pattern[index % pattern.size] * 80) }

      breaks = described_class.break_indexes(samples, threshold_seconds).sort

      expect(breaks.first..breaks.last).to all(satisfy { |index| breaks.include?(index) })
    end
  end
end
