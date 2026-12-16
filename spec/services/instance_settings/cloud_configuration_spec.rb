# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Cloud geocoding and map matching configuration' do
  around do |example|
    variables = InstanceSettings::Registry::DEFINITIONS.values.map(&:env_var)
    saved = variables.index_with { |name| ENV.fetch(name, nil) }
    variables.each { |name| ENV[name] = nil }
    InstanceSettings::Resolver.reset!
    example.run
  ensure
    saved.each { |name, value| ENV[name] = value }
    InstanceSettings::Resolver.reset!
  end

  before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

  it 'ignores saved geocoding and matching configuration when no environment variables are set' do
    user = create(:user)
    create(:service_setting, :geoapify, :active, user: user)
    InstanceSetting.create!(key: 'photon_api_host', value: 'saved.example.com')
    InstanceSetting.create!(key: 'photon_api_key', value: 'saved-geocoding-key')
    InstanceSetting.create!(key: 'geoapify_api_key', value: 'saved-geoapify-key')
    InstanceSetting.create!(key: 'map_matching_provider', value: 'chibigeo')
    InstanceSetting.create!(key: 'map_matching_api_key', value: 'saved-matching-key')
    InstanceSetting.create!(key: 'map_matching_enabled', value: true)
    InstanceSetting.create!(key: 'atlas_url', value: 'https://saved-atlas.example.com')

    expect(Geocoding::Config.for(user)).not_to be_enabled
    expect(DawarichSettings.reverse_geocoding_enabled?).to be(false)
    expect(DawarichSettings.map_matching_enabled?).to be(false)
    expect(MapMatching::Provider.name).to eq('atlas')
    expect(MapMatching::Provider).not_to be_configured
    expect(DawarichSettings.map_matching_api_key).to be_nil
    expect(DawarichSettings.atlas_url).to be_nil
  end

  it 'uses environment values for both services and ignores saved companion fields' do
    InstanceSetting.create!(key: 'photon_api_key', value: 'saved-geocoding-key')
    InstanceSetting.create!(key: 'photon_api_language', value: 'de')
    InstanceSetting.create!(key: 'photon_api_use_https', value: true)
    InstanceSetting.create!(key: 'reverse_geocoding_rps', value: 20)
    InstanceSetting.create!(key: 'map_matching_provider', value: 'atlas')
    InstanceSetting.create!(key: 'map_matching_enabled', value: false)
    InstanceSetting.create!(key: 'map_matching_api_key', value: 'saved-matching-key')
    ENV['PHOTON_API_HOST'] = 'photon.env.example.com'
    ENV['MAP_MATCHING_PROVIDER'] = 'chibigeo'
    ENV['MAP_MATCHING_ENABLED'] = 'true'
    ENV['MAP_MATCHING_API_KEY'] = 'environment-matching-key'

    geocoding = Geocoding::Config.for
    expect(geocoding.source).to eq(:env)
    expect(geocoding.host).to eq('photon.env.example.com')
    expect(geocoding.api_key).to be_nil
    expect(geocoding.language).to eq('en')
    expect(geocoding.use_https).to be(false)
    expect(geocoding.rps).to be_nil
    expect(DawarichSettings.map_matching_enabled?).to be(true)
    expect(MapMatching::Provider.name).to eq('chibigeo')
    expect(MapMatching::Provider).to be_configured
    expect(DawarichSettings.map_matching_api_key).to eq('environment-matching-key')

    ENV['MAP_MATCHING_ENABLED'] = 'false'
    expect(DawarichSettings.map_matching_enabled?).to be(false)
    ENV['PHOTON_API_HOST'] = ''
    ENV['MAP_MATCHING_API_KEY'] = ''
    expect(Geocoding::Config.for).not_to be_enabled
    expect(MapMatching::Provider).not_to be_configured
  end

  it 'ignores a previously loaded self-hosted settings snapshot on Cloud' do
    InstanceSetting.create!(key: 'photon_api_host', value: 'saved.example.com')
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
    expect(Geocoding::Config.for.host).to eq('saved.example.com')

    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    expect(Geocoding::Config.for).not_to be_enabled
  end

  it 'does not backfill environment values or old user settings on Cloud' do
    user = create(:user, admin: true)
    create(:service_setting, :geoapify, :active, user: user)
    InstanceSetting.create!(key: 'photon_api_language', value: 'de')
    ENV['MAP_MATCHING_API_KEY'] = 'environment-matching-key'

    expect { InstanceSettings::Backfill.call }.not_to change(InstanceSetting, :count)
    expect(InstanceSetting.find_by!(key: 'photon_api_language').value).to eq('de')
    expect(user.service_settings.service_geocoding).to exist
  end
end
