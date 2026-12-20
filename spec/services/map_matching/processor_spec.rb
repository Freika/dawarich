# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MapMatching::Processor do
  let(:client) { instance_double(MapMatching::Atlas::Client) }
  let(:points) do
    [
      MapMatching::Input::Point.new(id: 1, timestamp: 100, lon: 13.4, lat: 52.5, accuracy: 5.0),
      MapMatching::Input::Point.new(id: 2, timestamp: 110, lon: 13.41, lat: 52.51, accuracy: 5.0)
    ]
  end
  let(:walking) do
    MapMatching::Input::Portion.new(
      key: 'segment:1', transportation_mode: 'walking', atlas_mode: 'pedestrian',
      points:, start_index: 0, end_index: 1
    )
  end
  let(:train) do
    MapMatching::Input::Portion.new(
      key: 'segment:2', transportation_mode: 'train', atlas_mode: nil,
      points:, start_index: 0, end_index: 1
    )
  end

  before do
    allow(client).to receive(:version).and_return(version: '0.6.0', revision: 'abc')
    allow(client).to receive(:map_match)
  end

  it 'publishes a fully matched composite when every portion is accepted' do
    input = instance_double(MapMatching::Input, eligible?: true, portions: [walking])
    response = atlas_result(
      geometry: {
        'type' => 'LineString',
        'coordinates' => [[13.4, 52.5], [13.405, 52.505]]
      },
      stats: { 'matched' => 2, 'unmatched' => 0 }
    )
    allow(client).to receive(:map_match).and_return(response)

    result = described_class.new(input, client:).call

    expect(result.status).to eq(:matched)
    expect(result.path.num_geometries).to eq(1)
    expect(result.data.dig(:provider, :version)).to eq('0.6.0')
    expect(result.data.dig(:segments, 0, :result)).to eq('accepted')
  end

  it 'preserves unsupported portions and reports a partial result' do
    input = instance_double(MapMatching::Input, eligible?: true, portions: [walking, train])
    response = atlas_result(
      geometry: {
        'type' => 'MultiLineString',
        'coordinates' => [
          [[13.4, 52.5], [13.405, 52.505]],
          [[13.406, 52.506], [13.41, 52.51]]
        ]
      },
      stats: { 'matched' => 2 }
    )
    allow(client).to receive(:map_match).and_return(response)

    result = described_class.new(input, client:).call

    expect(result.status).to eq(:partial)
    expect(result.path.num_geometries).to eq(3)
    expect(result.data[:segments].last[:result]).to eq('unsupported')
  end

  it 'falls back and rejects when Atlas returns a terminal input error' do
    input = instance_double(MapMatching::Input, eligible?: true, portions: [walking])
    allow(client).to receive(:map_match).and_raise(
      MapMatching::Atlas::Client::InvalidRequest.new('bad input', code: 'invalid_input', status: 422)
    )

    result = described_class.new(input, client:).call

    expect(result.status).to eq(:rejected)
    expect(result.path).to be_nil
    expect(result.data.dig(:segments, 0, :reasons)).to eq(['invalid_input'])
  end

  it 'splits a long portion with one shared point, preserving rejected chunks and resuming by chunk' do
    stub_const('MapMatching::Chunks::MAX_POINTS', 3)
    samples = 5.times.map { |i| points.first.with(id: i, lon: 13.4 + i * 0.001, timestamp: 100 + i) }
    input = instance_double(MapMatching::Input, eligible?: true,
                            portions: [walking.with(points: samples, end_index: 4)])
    first = atlas_result(geometry: { 'type' => 'LineString', 'coordinates' => samples.first(3).map(&:coordinates) },
                         stats: { 'matched' => 3 })
    second = atlas_result(geometry: { 'type' => 'LineString', 'coordinates' => samples.last(3).map(&:coordinates) },
                          stats: { 'matched' => 0 })
    allow(client).to receive(:map_match).and_return(first, second)
    processor = described_class.new(input, client:)
    result = processor.call
    expect(result.status).to eq(:partial)
    expect(result.path.geometry_n(1).points.map(&:x)).to eq(samples.last(3).map(&:lon))
    expect(client).to have_received(:map_match).with(mode: 'pedestrian',
                                                     shape: samples.first(3).map(&:atlas_shape)).once
    resumed = described_class.new(input, client:, completed: processor.outcomes.take(1)).call
    expect(resumed.status).to eq(:partial)
    expect(client).to have_received(:map_match).with(mode: 'pedestrian',
                                                     shape: samples.last(3).map(&:atlas_shape)).twice
  end

  it 'splits long journeys by distance even when the point count is low' do
    samples = 4.times.map { |i| points.first.with(lon: 13.4 + i, timestamp: 100 + i * 300) }
    input = instance_double(MapMatching::Input, eligible?: true,
                            portions: [walking.with(points: samples, end_index: 3)])
    allow(client).to receive(:map_match) do |shape:, **|
      atlas_result(geometry: { 'type' => 'LineString', 'coordinates' => shape.map { |p| p.values_at(:lon, :lat) } },
                   stats: { 'matched' => shape.size })
    end
    expect(described_class.new(input, client:).call.status).to eq(:matched)
    expect(client).to have_received(:map_match).twice
  end

  it 'keeps the original between two fixes too far apart for a single request' do
    samples = points + [points.last.with(lon: 18.0, timestamp: 120)]
    portion = walking.with(points: samples, end_index: 2)
    input = instance_double(MapMatching::Input, eligible?: true, portions: [portion])
    allow(client).to receive(:map_match).and_return(
      atlas_result(geometry: { 'type' => 'LineString', 'coordinates' => points.map(&:coordinates) },
                   stats: { 'matched' => 2 })
    )
    result = described_class.new(input, client:).call
    expect(client).to have_received(:map_match).once
    expect(result.status).to eq(:partial)
    expect(result.path.geometry_n(1).points.map(&:x)).to eq([13.41, 18.0])
  end

  describe 'metrics' do
    let(:input) { instance_double(MapMatching::Input, eligible?: true, portions: [walking]) }
    let(:metrics) { Yabeda.dawarich_map_matching }

    before do
      allow(client).to receive(:map_match).and_return(
        atlas_result(geometry: { 'type' => 'LineString', 'coordinates' => [[13.4, 52.5], [13.41, 52.51]] },
                     stats: { 'matched' => 2 })
      )
    end

    it 'measures each Atlas request by mode' do
      expect { described_class.new(input, client:).call }
        .to measure_yabeda_histogram(metrics.request_duration_seconds).with_tags(atlas_mode: 'pedestrian')
    end

    it 'records the number of points sent for each segment' do
      expect { described_class.new(input, client:).call }
        .to measure_yabeda_histogram(metrics.segment_point_count).with_tags(atlas_mode: 'pedestrian').with(2)
    end

    it 'counts an Atlas failure by its code and still raises it' do
      allow(client).to receive(:map_match).and_raise(
        MapMatching::Atlas::Client::RateLimited.new('busy', code: 'capacity', status: 429)
      )

      expect do
        expect { described_class.new(input, client:).call }.to raise_error(MapMatching::Atlas::Client::RateLimited)
      end.to increment_yabeda_counter(metrics.atlas_errors_total).with_tags(code: 'capacity')
    end
  end

  def atlas_result(geometry:, stats:)
    MapMatching::Atlas::Client::Result.new(geometry:, stats:, meta: {})
  end
end
