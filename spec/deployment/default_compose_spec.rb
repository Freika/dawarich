# frozen_string_literal: true

require 'spec_helper'
require 'yaml'

RSpec.describe 'Default Compose deployment' do
  let(:compose) { YAML.safe_load_file(File.expand_path('../../docker/docker-compose.yml', __dir__)) }
  let(:app) { compose.fetch('services').fetch('dawarich_app') }

  it 'runs embedded jobs in a single Puma process by default' do
    expect(app.fetch('environment')).to include('SIDEKIQ_EMBEDDED' => 'true', 'WEB_CONCURRENCY' => '0')
    expect(app.fetch('command')).to eq(['bin/rails', 'server', '-p', '3000', '-b', '::'])
  end

  it 'defaults to two background threads with an environment override' do
    expect(app.fetch('environment').fetch('BACKGROUND_PROCESSING_CONCURRENCY'))
      .to eq('${BACKGROUND_PROCESSING_CONCURRENCY:-2}')
  end

  it 'leaves map matching editable unless the operator supplies an explicit value' do
    expect(app.fetch('environment')).to include(
      'MAP_MATCHING_ENABLED' => '${MAP_MATCHING_ENABLED:-}',
      'MAP_MATCHING_PROVIDER' => '${MAP_MATCHING_PROVIDER:-}'
    )
  end

  it 'passes explicit geocoders through without pinning empty defaults' do
    %w[GEOCODING_USE_MAP_MATCHING PHOTON_API_HOST PHOTON_API_KEY PHOTON_API_USE_HTTPS
       GEOAPIFY_API_KEY LOCATIONIQ_API_KEY NOMINATIM_API_HOST NOMINATIM_API_KEY NOMINATIM_API_USE_HTTPS].each do |name|
      expect(app.fetch('environment')[name]).to eq("${#{name}:-}")
    end
  end

  it 'allows embedded jobs sixty seconds to drain' do
    expect(app['stop_grace_period']).to eq('60s')
  end

  it 'ships one application service without a standalone worker or override' do
    expect(compose.fetch('services').keys).to match_array(%w[dawarich_app dawarich_db dawarich_redis])
    expect(File).not_to exist(File.expand_path('../../docker/docker-compose.embedded.yml', __dir__))
  end
end
