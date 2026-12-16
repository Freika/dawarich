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
