# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MapMatching::Valhalla::Client do
  subject(:client) { described_class.new(base_url: 'http://router.test:8002/base/') }

  let(:shape) { [{ lat: 52.5, lon: 13.4, time: 100, accuracy: 5 }, { lat: 52.51, lon: 13.41, time: 110 }] }
  let(:no_edge) { (2**64) - 1 }
  let(:endpoint) { 'http://router.test:8002/base/trace_attributes' }

  before { stub_host_addresses('router.test', '10.0.0.5') }

  it 'matches directly and decodes polyline6 into longitude-first coordinates without sharing credentials' do
    allow(DawarichSettings).to receive(:map_matching_api_key).and_return('unused')
    request = stub_request(:post, endpoint)
              .with(body: hash_including(costing: 'bicycle', shape_match: 'map_snap',
                                         shape: shape.map(&:stringify_keys)))
              .with { |req| !req.headers.key?('X-Api-Key') }
              .to_return(body: { shape: '_ajccB_{zpX_pR_pR', matched_points: [{ type: 'matched' },
                                                                              { type: 'interpolated' }] }.to_json)
    result = client.map_match(shape:, mode: 'bicycle')
    expect(request).to have_been_requested.once
    expect(result.geometry).to eq('type' => 'LineString', 'coordinates' => [[13.4, 52.5], [13.41, 52.51]])
    expect(result.stats).to include('matched' => 1, 'interpolated' => 1)
  end

  it 'does not connect independent paths across a gap in the edge indices' do
    stub_request(:post, endpoint).to_return(body: {
      shape: '_ajccB_{zpX_pR_pR_pR_pR_pR_pR', matched_points: [{ type: 'matched' }, { type: 'matched' }],
      edges: [{ begin_shape_index: 0, end_shape_index: 1 }, { begin_shape_index: 2, end_shape_index: 3 }]
    }.to_json)
    result = client.map_match(shape:, mode: 'auto')
    expect(result.geometry).to eq('type' => 'MultiLineString', 'coordinates' => [
                                    [[13.4, 52.5], [13.41, 52.51]], [[13.42, 52.52], [13.43, 52.53]]
                                  ])
  end

  it 'splits at a gap when a discontinuity matched point has Valhalla NO_EDGE index' do
    vienna_shape = [
      { lat: 48.19619, lon: 16.36349 },
      { lat: 48.19585, lon: 16.36368 },
      { lat: 48.19559, lon: 16.36423 }
    ]
    stub_request(:post, endpoint).to_return(body: {
      shape: '_ajccB_{zpX_pR_pR_pR_pR_pR_pR',
      matched_points: [
        { type: 'unmatched' },
        { type: 'matched', edge_index: no_edge, end_route_discontinuity: true },
        { type: 'matched', edge_index: 0 }
      ],
      edges: [
        { begin_shape_index: 0, end_shape_index: 1 },
        { begin_shape_index: 2, end_shape_index: 3 }
      ]
    }.to_json)
    result = client.map_match(shape: vienna_shape, mode: 'auto')
    expect(result.geometry).to eq('type' => 'MultiLineString', 'coordinates' => [
                                    [[13.4, 52.5], [13.41, 52.51]], [[13.42, 52.52], [13.43, 52.53]]
                                  ])
    expect(result.stats).to include('unmatched' => 1, 'matched' => 2, 'segments' => 2)
  end

  context 'when two edge ranges touch at a discontinuity' do
    def match_points(*points)
      stub_request(:post, endpoint).to_return(body: {
        shape: '_ajccB_{zpX_pR_pR_pR_pR',
        matched_points: points.map { |point| { type: 'matched' }.merge(point) },
        edges: [{ begin_shape_index: 0, end_shape_index: 1 }, { begin_shape_index: 1, end_shape_index: 2 }]
      }.to_json)
      client.map_match(shape: Array.new(points.size, shape.first), mode: 'auto')
    end

    it 'finds the edge after a gap without connecting the two sides' do
      result = match_points({ edge_index: 0 }, { edge_index: no_edge, end_route_discontinuity: true },
                            { edge_index: no_edge }, { edge_index: 1 })
      expect(result.geometry).to eq('type' => 'MultiLineString', 'coordinates' => [
                                      [[13.4, 52.5], [13.41, 52.51]], [[13.41, 52.51], [13.42, 52.52]]
                                    ])
    end

    it 'uses the preceding edge for the start of a gap' do
      result = match_points({ edge_index: 0 }, { edge_index: no_edge, begin_route_discontinuity: true },
                            { edge_index: 1 })
      expect(result.stats['segments']).to eq(2)
    end

    it 'rejects an unresolved break instead of returning a continuous route' do
      expect do
        match_points({ edge_index: 0 }, { edge_index: no_edge, end_route_discontinuity: true }, { edge_index: no_edge })
      end.to raise_error(MapMatching::Atlas::Client::MalformedResponse)
    end

    it 'keeps the following edge when a gap ends on the previous edge with no usable samples' do
      result = match_points({ edge_index: 0 }, { edge_index: no_edge, end_route_discontinuity: true },
                            { edge_index: 0 })
      expect(result.geometry).to eq('type' => 'LineString', 'coordinates' => [[13.41, 52.51], [13.42, 52.52]])
    end

    it 'keeps the preceding edge when a gap starts on the following edge with no usable samples' do
      result = match_points({ edge_index: 1 }, { edge_index: no_edge, begin_route_discontinuity: true },
                            { edge_index: 1 })
      expect(result.geometry).to eq('type' => 'LineString', 'coordinates' => [[13.4, 52.5], [13.41, 52.51]])
    end

    it 'still rejects a backwards jump at either side of a gap' do
      expect do
        match_points({ edge_index: 1 }, { edge_index: 0, end_route_discontinuity: true })
      end.to raise_error(MapMatching::Atlas::Client::MalformedResponse)
      expect do
        match_points({ edge_index: 1, begin_route_discontinuity: true }, { edge_index: 0 })
      end.to raise_error(MapMatching::Atlas::Client::MalformedResponse)
    end

    it 'does not borrow an edge across the next gap' do
      expect do
        match_points({ edge_index: 0 }, { edge_index: no_edge, end_route_discontinuity: true },
                     { edge_index: 1, end_route_discontinuity: true })
      end.to raise_error(MapMatching::Atlas::Client::MalformedResponse)
    end

    it 'does not treat a corrupt edge index as the no-edge sentinel' do
      expect do
        match_points({ edge_index: 0 }, { edge_index: 77, end_route_discontinuity: true }, { edge_index: 1 })
      end.to raise_error(MapMatching::Atlas::Client::MalformedResponse)
    end
  end

  context 'when Valhalla returns one edge index for both sides of a gap' do
    def match_visits(points)
      stub_request(:post, endpoint).to_return(body: {
        shape: '_ajccB_{zpX_pR_pR_pR_pR_pR_pR',
        edges: [{ begin_shape_index: 0, end_shape_index: 3 }],
        matched_points: points
      }.to_json)
      client.map_match(shape: Array.new(points.size, shape.first), mode: 'auto')
    end

    let(:before_gap) { { type: 'matched', edge_index: 0, lon: 13.41, lat: 52.51, begin_route_discontinuity: true } }
    let(:after_gap) { { type: 'matched', edge_index: 0, lon: 13.42, lat: 52.52, end_route_discontinuity: true } }

    it 'uses separate runs of snapped points without drawing the collapsed edge across the gap' do
      result = match_visits([{ type: 'matched', edge_index: 0, lon: 13.4, lat: 52.5 },
                             before_gap, { type: 'unmatched' }, after_gap,
                             { type: 'interpolated', edge_index: 0, lon: 13.43, lat: 52.53 }])

      request = a_request(:post, endpoint).with do |req|
        JSON.parse(req.body).dig('filters', 'attributes').include?('matched.point')
      end
      expect(request).to have_been_made.once
      expect(result.geometry).to eq('type' => 'MultiLineString', 'coordinates' => [
                                      [[13.4, 52.5], [13.41, 52.51]], [[13.42, 52.52], [13.43, 52.53]]
                                    ])
      expect(result.stats).to include('segments' => 2, 'unmatched' => 1)
    end

    it 'retains both snapped NO_EDGE boundaries on separate visits to the same edge' do
      result = match_visits([{ type: 'matched', edge_index: 0, lon: 13.4, lat: 52.5 },
                             before_gap.merge(edge_index: no_edge), { type: 'unmatched' },
                             after_gap.merge(edge_index: no_edge),
                             { type: 'matched', edge_index: 0, lon: 13.43, lat: 52.53 }])

      expect(result.geometry).to eq('type' => 'MultiLineString', 'coordinates' => [
                                      [[13.4, 52.5], [13.41, 52.51]], [[13.42, 52.52], [13.43, 52.53]]
                                    ])
      expect(result.stats).to include('segments' => 2, 'matched' => 4, 'unmatched' => 1)
    end

    it 'keeps consecutive snapped NO_EDGE fixes on their own side of a gap' do
      result = match_visits([{ type: 'matched', edge_index: 0, lon: 13.4, lat: 52.5 },
                             { type: 'interpolated', edge_index: no_edge, lon: 13.405, lat: 52.505 },
                             before_gap.merge(edge_index: no_edge), after_gap.merge(edge_index: no_edge),
                             { type: 'interpolated', edge_index: no_edge, lon: 13.425, lat: 52.525 },
                             { type: 'matched', edge_index: 0, lon: 13.43, lat: 52.53 }])

      expected = [
        [[13.4, 52.5], [13.405, 52.505], [13.41, 52.51]],
        [[13.42, 52.52], [13.425, 52.525], [13.43, 52.53]]
      ]
      expect(result.geometry['coordinates']).to eq(expected)
    end

    it 'keeps a usable run when its NO_EDGE boundary lacks a snapped position' do
      result = match_visits([{ type: 'matched', edge_index: 0, lon: 13.4, lat: 52.5 },
                             { type: 'matched', edge_index: 0, lon: 13.405, lat: 52.505 },
                             before_gap.merge(edge_index: no_edge, lat: nil), after_gap])

      expect(result.geometry).to eq('type' => 'LineString', 'coordinates' => [[13.4, 52.5], [13.405, 52.505]])
    end

    it 'respects consecutive gap flags even without an unmatched point between them' do
      result = match_visits([before_gap, after_gap, { type: 'matched', edge_index: 0, lon: 13.43, lat: 52.53 }])
      expect(result.geometry).to eq('type' => 'LineString', 'coordinates' => [[13.42, 52.52], [13.43, 52.53]])
    end

    it 'leaves two isolated fixes for quality rejection without a malformed-response retry' do
      result = match_visits([before_gap, { type: 'unmatched' }, after_gap])
      expect(result.stats['segments']).to eq(0)
      decision = MapMatching::QualityPolicy.call(geometry: result.geometry, stats: result.stats, input_point_count: 3)
      expect(decision).not_to be_accepted
    end
  end

  it 'rejects truncated shapes without publishing a partial line' do
    stub_request(:post, endpoint).to_return(body: {
      shape: '_ajccB_{zpX_pR_pR_', matched_points: [{ type: 'matched' }, { type: 'matched' }]
    }.to_json)
    expect { client.map_match(shape:, mode: 'auto') }.to raise_error(MapMatching::Atlas::Client::MalformedResponse)
  end

  it 'checks status without probing a location outside the configured region' do
    request = stub_request(:get, 'http://router.test:8002/base/status')
              .to_return(body: { version: '3.6.1', tileset_last_modified: 123 }.to_json)
    expect(client.health[:routing]).to eq('up')
    expect(client.version[:version]).to eq('3.6.1')
    expect(request).to have_been_requested.once
  end

  it 'reports unavailable routing when the service disables trace_attributes' do
    stub_request(:get, 'http://router.test:8002/base/status')
      .to_return(body: { version: '3.9.3', available_actions: %w[status route] }.to_json)
    expect(client.health[:routing]).to eq('down')
  end
end
