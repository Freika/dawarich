# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::MapMatchJob do
  let(:user) { create(:user) }
  let(:from) { 15.minutes.ago.to_i }
  let(:track) do
    create(:track, user:, start_at: Time.zone.at(from), end_at: Time.zone.at(from + 10),
                   original_path: 'LINESTRING(13.4 52.5, 13.41 52.51)',
                   map_matching_status: :pending)
  end
  let(:factory) { RGeo::Geographic.spherical_factory(srid: 4326) }
  let(:path) do
    points = [factory.point(13.4, 52.5), factory.point(13.41, 52.51)]
    factory.multi_line_string([factory.line_string(points)])
  end

  before do
    allow(DawarichSettings).to receive_messages(map_matching_enabled?: true, atlas_url: 'http://atlas:4567')
    create(:point, user:, track:, timestamp: from, longitude: 13.4, latitude: 52.5)
    create(:point, user:, track:, timestamp: from + 10, longitude: 13.41, latitude: 52.51)
    Tracks::MapMatching::LivePoints.record(user.id, track.points.ids)
    create(:track_segment, :anchored, track:, transportation_mode: :walking,
                                      start_at: Time.zone.at(from), end_at: Time.zone.at(from + 10))
  end

  it 'publishes a standalone Valhalla match and never forwards queued points to a changed endpoint' do
    allow(DawarichSettings).to receive_messages(map_matching_provider: 'valhalla', valhalla_url: 'http://router.test')
    stub_host_addresses('router.test', '10.0.0.5')
    stub_request(:get, 'http://router.test/status').to_return(body: { version: '3.6.1' }.to_json)
    request = stub_request(:post, 'http://router.test/trace_attributes').to_return(body: {
      shape: '_ajccB_{zpX_pR_pR', matched_points: [{ type: 'matched' }, { type: 'matched' }]
    }.to_json)
    digest = MapMatching::Fingerprint.call(MapMatching::Input.new(track))
    track.update!(map_matching_input_digest: digest)
    described_class.perform_now(track.id, digest)
    expect(track.reload).to be_map_matching_status_matched
    expect(track.matched_path.geometry_n(0).points.map(&:x)).to eq([13.4, 13.41])
    expect(request).to have_been_requested.once

    track.update!(map_matching_status: :pending)
    allow(DawarichSettings).to receive(:valhalla_url).and_return('https://new.test')
    described_class.perform_now(track.id, digest)
    expect(track.reload.map_matching_status).to be_nil
    expect(request).to have_been_requested.once
  end

  it 'uses the verified destination even when settings change after the digest check' do
    allow(DawarichSettings).to receive_messages(map_matching_provider: 'valhalla', valhalla_url: 'http://router.test')
    stub_host_addresses('router.test', '10.0.0.5')
    stub_request(:get, 'http://router.test/status').to_return(body: { version: '3.6.1' }.to_json)
    request = stub_request(:post, 'http://router.test/trace_attributes').to_return(body: {
      shape: '_ajccB_{zpX_pR_pR', matched_points: [{ type: 'matched' }, { type: 'matched' }]
    }.to_json)
    digest = MapMatching::Fingerprint.call(MapMatching::Input.new(track))
    track.update!(map_matching_input_digest: digest)
    allow(MapMatching::Fingerprint).to receive(:call).and_wrap_original do |original, input|
      original.call(input).tap { allow(DawarichSettings).to receive(:map_matching_provider).and_return('atlas') }
    end

    described_class.perform_now(track.id, digest)

    expect(request).to have_been_requested.once
    expect(track.reload.map_matching_data.dig('provider', 'name')).to eq('valhalla')
  end

  it 'runs ChibiGeo through the normal job with no Atlas URL and preserves recorded geometry' do
    allow(DawarichSettings).to receive_messages(map_matching_provider: 'chibigeo',
                                                map_matching_api_key: 'job-matching-key', atlas_url: nil)
    stub_host_addresses('app.chibigeo.com', '93.184.216.34')
    stub_request(:get, 'https://app.chibigeo.com/v1/version')
      .to_return(status: 200, body: { data: { version: '0.6.1' } }.to_json)
    request = stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
              .with(headers: { 'X-Api-Key' => 'job-matching-key' })
              .to_return(status: 200, body: {
                data: { geometry: { type: 'LineString', coordinates: [[13.4, 52.5], [13.405, 52.506], [13.41, 52.51]] },
                        stats: { matched: 2, unmatched: 0 } }, meta: { mode: 'pedestrian' }
              }.to_json)
    digest = MapMatching::Fingerprint.call(MapMatching::Input.new(track))
    track.update!(map_matching_input_digest: digest)
    original = track.original_path.as_text
    recorded = track.points.order(:id).pluck(:id, :timestamp)

    described_class.perform_now(track.id, digest)

    expect(track.reload).to be_map_matching_status_matched
    expect(track.matched_path).to be_present
    expect(track.map_matching_data.dig('provider', 'name')).to eq('chibigeo')
    expect(track.original_path.as_text).to eq(original)
    expect(track.points.order(:id).pluck(:id, :timestamp)).to eq(recorded)
    expect(track.map_matching_data.to_json).not_to include('job-matching-key')
    expect(request).to have_been_requested.once
  end

  it 'resumes at the failed ChibiGeo portion and discards the checkpoint on success' do
    allow(DawarichSettings).to receive_messages(map_matching_provider: 'chibigeo',
                                                map_matching_api_key: 'job-matching-key', atlas_url: nil)
    create(:point, user:, track:, timestamp: from + 20, longitude: 13.42, latitude: 52.52)
    Tracks::MapMatching::LivePoints.record(user.id, track.points.ids)
    create(:track_segment, :anchored, track:, transportation_mode: :cycling,
                                      start_at: Time.zone.at(from + 10), end_at: Time.zone.at(from + 20))
    stub_host_addresses('app.chibigeo.com', '93.184.216.34')
    stub_request(:get, 'https://app.chibigeo.com/v1/version')
      .to_return(status: 200, body: { data: { version: '0.6.1' } }.to_json)
    endpoint = 'https://app.chibigeo.com/v1/map-match'
    walking = stub_request(:post, endpoint).with(body: hash_including(mode: 'pedestrian'))
                                           .to_return(status: 200, body: match_response([[13.4, 52.5], [13.41, 52.51]]))
    cycling = stub_request(:post, endpoint).with(body: hash_including(mode: 'bicycle'))
                                           .to_return({ status: 503, headers: { 'Retry-After' => '5' } },
                                                      { status: 200,
body: match_response([[13.41, 52.51], [13.42, 52.52]]) })
    digest = MapMatching::Fingerprint.call(MapMatching::Input.new(track.reload))
    track.update!(map_matching_input_digest: digest)

    described_class.perform_now(track.id, digest)
    expect(track.reload.map_matching_data.fetch('completed_portions').size).to eq(1)
    expect(track.matched_path).to be_nil
    perform_enqueued_jobs(only: described_class)

    expect(track.reload).to be_map_matching_status_matched
    expect(track.matched_path.num_geometries).to eq(2)
    expect(track.map_matching_data).not_to have_key('completed_portions')
    expect(walking).to have_been_requested.once
    expect(cycling).to have_been_requested.twice
  end

  def match_response(coordinates)
    { data: { geometry: { type: 'LineString', coordinates: }, stats: { matched: 2 } }, meta: {} }.to_json
  end

  it 'honors a gateway Retry-After and stops after five failed executions' do
    allow(DawarichSettings).to receive_messages(map_matching_provider: 'chibigeo',
                                                map_matching_api_key: 'job-matching-key', atlas_url: nil)
    stub_host_addresses('app.chibigeo.com', '93.184.216.34')
    stub_request(:get, 'https://app.chibigeo.com/v1/version')
      .to_return(status: 200, body: { data: { version: '0.6.1' } }.to_json)
    request = stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
              .to_return(status: 503, headers: { 'Retry-After' => '7' })
    digest = MapMatching::Fingerprint.call(MapMatching::Input.new(track))
    track.update!(map_matching_input_digest: digest)

    expect { described_class.perform_now(track.id, digest) }
      .to have_enqueued_job(described_class).with(track.id, digest)
      .at(a_value_within(1.second).of(7.seconds.from_now))
    expect(track.reload).to be_map_matching_status_pending
    expect(request).to have_been_requested.once
    clear_enqueued_jobs

    perform_enqueued_jobs(only: described_class) { described_class.perform_later(track.id, digest) }

    expect(request).to have_been_requested.times(6)
    expect(track.reload).to be_map_matching_status_failed
    expect(track.map_matching_data.dig('error', 'attempt')).to eq(5)
    expect(track.map_matching_data.to_json).not_to include('job-matching-key')
  end

  it 'publishes a result only for the current digest' do
    input = MapMatching::Input.new(track)
    digest = MapMatching::Fingerprint.call(input)
    track.update!(map_matching_input_digest: digest)
    result = MapMatching::Processor::Result.new(
      status: :matched, path:, data: { schema_version: 1, segments: [] }
    )
    processor = instance_double(MapMatching::Processor, call: result)
    allow(MapMatching::Processor).to receive(:new).and_return(processor)

    described_class.perform_now(track.id, digest)

    expect(track.reload).to be_map_matching_status_matched
    expect(track.matched_path).to be_present
    expect(track.map_matched_at).to be_present
  end

  it 'publishes without changing the track revision the map editor checks, and invalidates its tiles' do
    input = MapMatching::Input.new(track)
    digest = MapMatching::Fingerprint.call(input)
    track.update!(map_matching_input_digest: digest)
    result = MapMatching::Processor::Result.new(
      status: :matched, path:, data: { schema_version: 1, segments: [] }
    )
    allow(MapMatching::Processor).to receive(:new).and_return(instance_double(MapMatching::Processor, call: result))
    tile_epoch = -> { Tracks::TileEpoch.etag_component(user.id, track.start_at.to_i, track.end_at.to_i) }
    epoch_before = tile_epoch.call

    expect { described_class.perform_now(track.id, digest) }.not_to(change { track.reload.lock_version })
    expect(track).to be_map_matching_status_matched
    expect(tile_epoch.call).not_to eq(epoch_before)
  end

  it 'records a terminal failure without changing the track revision' do
    input = MapMatching::Input.new(track)
    digest = MapMatching::Fingerprint.call(input)
    track.update!(map_matching_input_digest: digest)
    processor = instance_double(MapMatching::Processor)
    allow(MapMatching::Processor).to receive(:new).and_return(processor)
    allow(processor).to receive(:call).and_raise(
      MapMatching::Atlas::Client::ProviderError.new('boom', code: 'http_error', status: 418)
    )

    expect { described_class.perform_now(track.id, digest) }.not_to(change { track.reload.lock_version })
    expect(track).to be_map_matching_status_failed
  end

  describe 'metrics' do
    let(:metrics) { Yabeda.dawarich_map_matching }
    let(:digest) do
      MapMatching::Fingerprint.call(MapMatching::Input.new(track)).tap do |value|
        track.update!(map_matching_input_digest: value)
      end
    end

    before do
      result = MapMatching::Processor::Result.new(
        status: :partial, path:,
        data: { schema_version: 1, segments: [
          { atlas_mode: 'pedestrian', result: 'accepted', reasons: [] },
          { atlas_mode: 'bicycle', result: 'rejected', reasons: %w[no_matched_points] }
        ] }
      )
      allow(MapMatching::Processor).to receive(:new).and_return(instance_double(MapMatching::Processor, call: result))
    end

    it 'counts the published track by status' do
      expect { described_class.perform_now(track.id, digest) }
        .to increment_yabeda_counter(metrics.tracks_total).with_tags(status: 'partial')
    end

    it 'counts each published segment by mode, result and reason' do
      expect { described_class.perform_now(track.id, digest) }
        .to increment_yabeda_counter(metrics.segments_total)
        .with_tags(atlas_mode: 'bicycle', result: 'rejected', reason: 'no_matched_points')
    end

    it 'counts nothing for a superseded digest' do
      expect { described_class.perform_now(track.id, 'superseded') }
        .not_to increment_yabeda_counter(metrics.tracks_total)
    end

    it 'counts a terminal failure' do
      allow(MapMatching::Processor).to receive(:new).and_return(
        instance_double(MapMatching::Processor).tap do |processor|
          allow(processor).to receive(:call).and_raise(
            MapMatching::Atlas::Client::ProviderError.new('boom', code: 'http_error', status: 418)
          )
        end
      )

      expect { described_class.perform_now(track.id, digest) }
        .to increment_yabeda_counter(metrics.tracks_total).with_tags(status: 'failed')
    end
  end

  it 'cannot overwrite a newer digest' do
    track.update!(map_matching_input_digest: 'newer')
    allow(MapMatching::Processor).to receive(:new)

    described_class.perform_now(track.id, 'older')

    expect(MapMatching::Processor).not_to have_received(:new)
    expect(track.reload).to be_map_matching_status_pending
    expect(track.map_matching_input_digest).to eq('newer')
  end

  it 'is a no-op if map matching is disabled while queued' do
    allow(DawarichSettings).to receive(:map_matching_enabled?).and_return(false)

    described_class.perform_now(track.id, 'digest')

    expect(track.reload).to be_map_matching_status_pending
  end

  it 'stores only a normalized terminal error' do
    input = MapMatching::Input.new(track)
    digest = MapMatching::Fingerprint.call(input)
    track.update!(map_matching_input_digest: digest)
    processor = instance_double(MapMatching::Processor)
    allow(MapMatching::Processor).to receive(:new).and_return(processor)
    allow(processor).to receive(:call).and_raise(
      MapMatching::Atlas::Client::ProviderError.new('upstream secret', code: 'http_error', status: 418)
    )

    described_class.perform_now(track.id, digest)

    expect(track.reload).to be_map_matching_status_failed
    expect(track.map_matching_data.dig('error', 'code')).to eq('http_error')
    expect(track.map_matching_data.to_json).not_to include('upstream secret')
  end

  context 'with a current pending claim' do
    let!(:digest) do
      MapMatching::Fingerprint.call(MapMatching::Input.new(track)).tap do |value|
        track.update!(map_matching_input_digest: value)
      end
    end

    [ActiveJob::EnqueueError, RedisClient::CannotConnectError].each do |error|
      it "records a failed match if #{error} prevents a rate-limit retry" do
        allow_any_instance_of(MapMatching::Processor).to receive(:call)
          .and_raise(MapMatching::Atlas::Client::RateLimited.new('busy', code: 'capacity', status: 429))
        allow(described_class.queue_adapter).to receive(:enqueue_at).and_raise(error, 'queue unavailable')
        allow(ExceptionReporter).to receive(:call)
        described_class.perform_now(track.id, digest)
        expect(track.reload).to be_map_matching_status_failed
        expect(track.map_matching_data.dig('error', 'code')).to eq('enqueue_failed')
      end
    end

    it 'shares a five-attempt limit across rate limiting and provider outages' do
      stub_host_addresses('atlas', '93.184.216.34')
      stub_request(:get, 'http://atlas:4567/api/v1/version')
        .to_return(status: 200, body: { data: { version: '0.6.1' } }.to_json)
      request = stub_request(:post, 'http://atlas:4567/api/v1/map-match')
                .to_return({ status: 429 }, { status: 503 }, { status: 429 }, { status: 503 })
      perform_enqueued_jobs(only: described_class) { described_class.perform_later(track.id, digest) }
      expect(request).to have_been_requested.times(5)
      expect(track.reload).to be_map_matching_status_failed
      expect(track.map_matching_data.dig('error', 'attempt')).to eq(5)
    end

    it 'does not send traces after account deletion' do
      user.update_column(:deleted_at, Time.current)
      expect(MapMatching::Processor).not_to receive(:new)
      described_class.perform_now(track.id, digest)
    end

    it 'releases the claim when disabled between scheduling and execution' do
      allow(DawarichSettings).to receive(:map_matching_enabled?).and_return(false)
      described_class.perform_now(track.id, digest)
      expect(track.reload.map_matching_status).to be_nil
      expect(track.map_matching_input_digest).to be_nil
    end

    it 'rechecks sample membership at execution time' do
      Flipper.enable(:map_matching_shadow_mode)
      Flipper.enable_actor(:map_matching_preview, user)
      expect(MapMatching::Processor).not_to receive(:new)
      described_class.perform_now(track.id, digest)
      expect(track.reload.map_matching_status).to be_nil
    end
  end
end
