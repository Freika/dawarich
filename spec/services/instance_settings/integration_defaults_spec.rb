# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Shared map service defaults' do
  def store(**values)
    values.each { |key, value| InstanceSettings::Resolver.set(key, value) }
  end

  def use_uncached_lookups
    use_real_geocoding_lookups
    allow_any_instance_of(Geocoder::Lookup::Base).to receive(:cache).and_return(nil)
  end

  it 'keeps historical lookups off after saving only a matching connection' do
    InstanceSettings::Resolver.set(:map_matching_api_key, 'matching-only')
    expect(Geocoding::Config.resolved_config).not_to be_enabled
    expect(ReverseGeocodingJob).not_to receive(:enqueue_points)
    Points::NightlyReverseGeocodingJob.perform_now
    InstanceSettings::Resolver.set(:geocoding_use_map_matching, true)
    expect(Geocoding::Config.resolved_config).to be_enabled
  end

  it 'publishes a change of destination only after clearing the previous credential' do
    store(photon_api_host: 'app.chibigeo.com/v1/photon', photon_api_key: 'old-key')
    observations = []
    allow(InstanceSettings::Notifier).to receive(:publish) do
      config = Geocoding::Config.for
      observations << [config.host, config.api_key]
    end
    InstanceSettings::Resolver.set_many(photon_api_host: 'photon:2322', photon_api_key: nil)
    expect(observations).to eq([['photon:2322', nil], ['photon:2322', nil]])
  end

  it 'uses the Photon ChibiGeo key for matching without enabling matching or copying the key' do
    store(photon_api_host: 'app.chibigeo.com/v1/photon', photon_api_key: 'geo-key')
    expect(MapMatching::Provider.name).to eq('chibigeo')
    expect(MapMatching::Provider).to be_configured
    expect(MapMatching::Provider).not_to be_enabled
    expect(DawarichSettings.map_matching_api_key).to eq('geo-key')
    expect(InstanceSetting.exists?(key: 'map_matching_api_key')).to be(false)
    store(photon_api_key: 'rotated')
    expect(DawarichSettings.map_matching_api_key).to eq('rotated')
    store(map_matching_api_key: 'dedicated')
    expect(DawarichSettings.map_matching_api_key).to eq('dedicated')
    expect(Geocoding::Config.for.api_key).to eq('rotated')
  end

  it 'uses ChibiGeo on Cloud over HTTPS, but never lends its key to a custom Photon host' do
    ENV['GEOCODING_USE_MAP_MATCHING'] = 'true'
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    ENV['MAP_MATCHING_PROVIDER'] = 'chibigeo'
    ENV['MAP_MATCHING_API_KEY'] = 'matching-key'
    expect(DawarichSettings.reverse_geocoding_enabled?).to be(true)
    expect(Geocoding::Config.for).to have_attributes(provider: :photon, host: 'app.chibigeo.com/v1/photon',
                                                     api_key: 'matching-key', use_https: true)
    %w[photon:2322 app.chibigeo.com.evil.test/v1/photon app.chibigeo.com:8443/v1/photon].each do |host|
      ENV['PHOTON_API_HOST'] = host
      expect(Geocoding::Config.for).to have_attributes(host:, api_key: nil)
    end
  end

  it 'only sends the shared credential to ChibiGeo' do
    store(geocoding_use_map_matching: true)
    use_uncached_lookups
    ENV['MAP_MATCHING_API_KEY'] = 'matching-key'
    response = { body: '{"features":[]}', headers: { 'Content-Type' => 'application/json' } }
    shared = stub_request(:get, %r{\Ahttps://app\.chibigeo\.com/v1/photon/reverse\?})
             .with(headers: { 'X-Api-Key' => 'matching-key' }).to_return(response)
    custom = stub_request(:get, %r{\Ahttp://photon:2322/reverse\?})
             .with { |request| !request.headers.key?('X-Api-Key') }.to_return(response)

    Geocoding::Search.call(user: nil, query: [51.34, 12.37])
    store(photon_api_host: 'photon:2322')
    Geocoding::Search.call(user: nil, query: [51.34, 12.37])
    expect(shared).to have_been_requested.once
    expect(custom).to have_been_requested.once
  end

  it 'makes a real geocoder lookup through the Atlas Photon proxy and respects the explicit chain' do
    store(geocoding_use_map_matching: true)
    use_uncached_lookups
    ENV['ATLAS_URL'] = 'https://atlas.test:4567/prefix/'
    expect(Geocoding::Config.for).to have_attributes(host: 'atlas.test:4567/prefix/api/v1/photon', use_https: true)
    request = stub_request(:get, %r{\Ahttps://atlas\.test:4567/prefix/api/v1/photon/reverse\?})
              .to_return(body: '{"features":[]}', headers: { 'Content-Type' => 'application/json' })
    Geocoding::Search.call(user: nil, query: [51.34, 12.37])
    expect(request).to have_been_requested.once
    store(nominatim_api_host: 'nominatim.local')
    expect(Geocoding::Config.for.provider).to eq(:nominatim)
    ENV['GEOAPIFY_API_KEY'] = 'another-key'
    expect(Geocoding::Config.for.provider).to eq(:geoapify)
  end

  it 'recognizes Atlas Photon endpoints in reverse and preserves a dedicated URL or Valhalla' do
    ENV['PHOTON_API_HOST'] = 'atlas.test:443/proxy/api/v1/photon/'
    ENV['PHOTON_API_USE_HTTPS'] = 'true'
    expect(DawarichSettings.atlas_url).to eq('https://atlas.test:443/proxy')
    expect(MapMatching::Provider).to be_configured
    store(atlas_url: 'http://other:4567')
    expect(DawarichSettings.atlas_url).to eq('http://other:4567')
    store(map_matching_provider: 'valhalla', valhalla_url: 'http://valhalla:8002')
    expect(MapMatching::Provider.name).to eq('valhalla')
    expect(Geocoding::Config.for.host).to eq(ENV.fetch('PHOTON_API_HOST'))
  end

  it 'does not treat an ordinary Photon key or an invalid Atlas URL as a shared service' do
    store(geocoding_use_map_matching: true)
    store(photon_api_host: 'photon.local', photon_api_key: 'internal')
    expect(DawarichSettings.map_matching_api_key).to be_nil
    expect(DawarichSettings.atlas_url).to be_nil
    store(photon_api_host: nil, photon_api_key: nil)
    ENV['ATLAS_URL'] = 'https://user:password@atlas.test'
    expect(Geocoding::Config.for).not_to be_enabled
  end
end
