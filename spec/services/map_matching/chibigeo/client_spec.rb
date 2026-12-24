# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MapMatching::Chibigeo::Client do
  include ActiveSupport::Testing::TimeHelpers
  subject(:client) { described_class.new(api_key: 'test-matching-key') }

  let(:provider_error) { MapMatching::Atlas::Client::ProviderError }
  let(:unavailable) { MapMatching::Atlas::Client::Unavailable }
  let(:rate_limited) { MapMatching::Atlas::Client::RateLimited }

  let(:payload) do
    { data: { geometry: { type: 'LineString', coordinates: [[13.3777, 52.5163], [13.381, 52.517]] },
              stats: { matched: 2, unmatched: 0 } }, meta: { mode: 'pedestrian' } }
  end

  before { stub_host_addresses('app.chibigeo.com', '93.184.216.34') }

  it 'authenticates matching with the inherited ChibiGeo Photon key' do
    ENV['PHOTON_API_HOST'] = 'app.chibigeo.com/v1/photon'
    ENV['PHOTON_API_KEY'] = 'geocoding-key'
    request = stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
              .with(headers: { 'X-Api-Key' => 'geocoding-key' }).to_return(status: 200, body: payload.to_json)

    MapMatching::Provider.client.health
    expect(request).to have_been_requested.once
  end

  it 'posts recorded points to the public API with header authentication only' do
    request = stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
              .with(headers: { 'X-Api-Key' => 'test-matching-key' },
                    body: hash_including('mode' => 'bicycle', 'format' => 'geojson',
                                         'shape' => [{ 'lat' => 52.5, 'lon' => 13.4, 'time' => 100 }]))
              .to_return(status: 200, body: payload.to_json)

    result = client.map_match(shape: [{ lat: 52.5, lon: 13.4, time: 100 }], mode: 'bicycle')

    expect(result.stats['matched']).to eq(2)
    expect(request).to have_been_requested.once
  end

  it 'checks matching with a real two-point request rather than treating liveness as readiness' do
    stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
      .with(headers: { 'X-Api-Key' => 'test-matching-key' }, body: hash_including('mode' => 'pedestrian'))
      .to_return(status: 200, body: payload.to_json)

    expect(client.health).to eq(status: 'ok', routing: 'up')
  end

  it 'does not report ready for a successful response with no matched observations' do
    payload[:data][:stats] = { matched: 0, unmatched: 2 }
    stub_request(:post, 'https://app.chibigeo.com/v1/map-match').to_return(status: 200, body: payload.to_json)

    expect { client.health }.to raise_error(MapMatching::Atlas::Client::MalformedResponse)
  end

  it 'reads the public upstream version without sending the key' do
    request = stub_request(:get, 'https://app.chibigeo.com/v1/version')
              .with { |req| req.headers['X-Api-Key'].nil? }
              .to_return(status: 200, body: { data: { version: '0.6.1', revision: 'abc' } }.to_json)

    expect(client.version).to eq(version: '0.6.1', revision: 'abc')
    expect(request).to have_been_requested.once
  end

  it 'keeps an authentication failure terminal without echoing the key or response body' do
    stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
      .to_return(status: 401, body: 'test-matching-key secret upstream text')

    expect { client.map_match(shape: [], mode: 'auto') }.to raise_error(provider_error) do |e|
      expect(e.code).to eq('authentication_failed')
      expect(e).not_to be_transient
      expect(e.message).not_to include('test-matching-key', 'secret upstream text')
    end
  end

  it 'does not forward credentials to redirects or make another request' do
    stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
      .to_return(status: 307, headers: { 'Location' => 'https://another.example.test/matching' })

    expect { client.map_match(shape: [], mode: 'auto') }.to raise_error(MapMatching::Atlas::Client::ProviderError)
    expect(a_request(:any, 'https://another.example.test/matching')).not_to have_been_made
  end

  it 'rejects a private DNS answer before sending credentials even on self-hosted Dawarich' do
    stub_host_addresses('app.chibigeo.com', '127.0.0.1')
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

    expect { client.map_match(shape: [], mode: 'auto') }.to raise_error(MapMatching::Atlas::Client::Error) do |e|
      expect(e.code).to eq('invalid_url')
    end
    expect(a_request(:any, 'https://app.chibigeo.com/v1/map-match')).not_to have_been_made
  end

  it 'respects Retry-After even when the response is JSON null' do
    stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
      .to_return(status: 429, body: 'null', headers: { 'Retry-After' => '5' })

    expect { client.map_match(shape: [], mode: 'auto') }.to raise_error(rate_limited) do |e|
      expect(e.retry_after).to eq(5)
    end
  end

  it 'retains delay-seconds and HTTP-date Retry-After for busy responses' do
    travel_to Time.utc(2026, 10, 28, 12) do
      stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
        .to_return(status: 429, headers: { 'Retry-After' => '3' })
        .then.to_return(status: 429, headers: { 'Retry-After' => 'Wed, 28 Oct 2026 12:00:07 GMT' })

      [3, 7].each do |delay|
        expect { client.map_match(shape: [], mode: 'auto') }.to raise_error(rate_limited) do |e|
          expect(e.retry_after).to eq(delay)
        end
      end
    end
  end

  it 'does not retry an exhausted account quota as matching capacity' do
    stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
      .to_return(status: 429, body: { error: 'limit_exceeded' }.to_json)

    expect { client.map_match(shape: [], mode: 'auto') }.to raise_error(provider_error) do |e|
      expect(e.code).to eq('quota_exceeded')
      expect(e).not_to be_transient
    end
  end
  it 'keeps service failures retryable and preserves their Retry-After' do
    stub_request(:post, 'https://app.chibigeo.com/v1/map-match')
      .to_return(status: 503, headers: { 'Retry-After' => '7' })

    expect { client.map_match(shape: [], mode: 'auto') }.to raise_error(unavailable) do |e|
      expect(e).to be_transient
      expect(e.retry_after).to eq(7)
    end
  end
end
