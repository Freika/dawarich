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
