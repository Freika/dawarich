# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'OIDC login with configured application hosts' do
  let(:application_hosts) { 'dawarich.example.test, mobile.example.test' }
  let(:oidc_environment) do
    {
      'APPLICATION_HOSTS' => application_hosts,
      'OIDC_CLIENT_ID' => 'synthetic-client',
      'OIDC_CLIENT_SECRET' => 'synthetic-secret',
      'OIDC_ISSUER' => 'https://127.0.0.1:64052',
      'OIDC_DISCOVERY' => 'false',
      'OIDC_HOST' => '127.0.0.1',
      'OIDC_PORT' => '64052',
      'OIDC_SCHEME' => 'https',
      'OIDC_AUTHORIZATION_ENDPOINT' => '/synthetic-oidc/authorize',
      'OIDC_REDIRECT_URI' => 'https://dawarich.example.test/users/auth/openid_connect/callback'
    }
  end
  let(:log_output) { StringIO.new }

  around do |example|
    original_environment = ENV.to_h.slice(*oidc_environment.keys)
    original_providers = Devise.omniauth_configs.dup
    original_stretches = Devise.stretches
    original_allowed_hosts = OmniAuth.config.allowed_hosts
    original_full_host = OmniAuth.config.full_host
    ENV.update(oidc_environment)

    example.run
  ensure
    oidc_environment.each_key { |key| ENV.delete(key) }
    ENV.update(original_environment)
    Devise.omniauth_configs.replace(original_providers)
    Devise.stretches = original_stretches
    OmniAuth.config.allowed_hosts = original_allowed_hosts
    OmniAuth.config.full_host = original_full_host
  end

  before do
    stub_const('SELF_HOSTED', true)
    # The suite normally bypasses the real request phase with OmniAuth mocks.
    allow(OmniAuth.config).to receive(:test_mode).and_return(false)
    allow(OmniAuth).to receive(:logger).and_return(Logger.new(log_output, level: Logger::WARN))
    # Devise's failure action needs Warden, which a bare strategy call lacks.
    allow(OmniAuth.config).to receive(:on_failure).and_return(
      ->(env) { [302, { 'location' => "/failure?message=#{env['omniauth.error.type']}" }, []] }
    )
  end

  # Re-read the application initializer with synthetic OIDC settings.
  # Warden is already configured by Rails boot and needs no additional hooks.
  def load_devise_initializer
    allow(Devise).to receive(:warden)
    load Rails.root.join('config/initializers/devise.rb')
  end

  def start_oidc_login(url)
    provider = Devise.omniauth_configs.fetch(:openid_connect)
    strategy = provider.strategy_class.new(->(_env) { [404, {}, []] }, *provider.args)
    request = Rack::MockRequest.env_for(
      "#{url}#{OmniAuth.config.path_prefix}/openid_connect",
      method: 'POST', 'rack.session' => {}
    )

    status, headers, = strategy.call(request)
    [status, URI.parse(headers.fetch('location'))]
  end

  it 'redirects to the OIDC provider without warning about an untrusted request host' do
    load_devise_initializer

    status, redirect = start_oidc_login('https://dawarich.example.test')

    expect(status).to eq(302)
    expect(redirect.host).to eq('127.0.0.1')
    expect(redirect.path).to eq('/synthetic-oidc/authorize')
    expect(URI.decode_www_form(redirect.query).to_h).to include(
      'client_id' => 'synthetic-client',
      'redirect_uri' => oidc_environment.fetch('OIDC_REDIRECT_URI')
    )
    expect(log_output.string).to eq('')
  end

  it 'refuses to start a login from a host outside the application hosts' do
    load_devise_initializer

    _status, redirect = start_oidc_login('https://forged.example.test')

    expect(redirect.host).not_to eq('127.0.0.1')
    expect(URI.decode_www_form(redirect.query.to_s).to_h).to include('message' => 'invalid_host')
  end

  context 'when the application hosts use subdomain and port entries' do
    let(:application_hosts) { '.example.test, dawarich.example.org:8443, [::1]:3000' }

    it 'accepts every host that Rails accepts for those entries' do
      load_devise_initializer

      %w[
        https://example.test https://maps.example.test https://dawarich.example.org:8443 http://[::1]:3000
      ].each do |url|
        _status, redirect = start_oidc_login(url)

        expect(redirect.host).to eq('127.0.0.1'), "expected #{url} to reach the OIDC provider"
      end
    end
  end

  context 'when the application hosts contain subnets' do
    let(:application_hosts) { 'dawarich.example.test, 172.16.0.0/12, fd00::/8, 10.0.0.0/99' }

    it 'accepts the addresses of the subnets and refuses all others' do
      load_devise_initializer

      %w[https://dawarich.example.test http://172.20.1.2:3000 http://[fd00::1]:3000].each do |url|
        _status, redirect = start_oidc_login(url)

        expect(redirect.host).to eq('127.0.0.1'), "expected #{url} to reach the OIDC provider"
      end

      %w[http://172.32.0.1:3000 http://10.0.0.1:3000 http://[fe80::1]:3000 https://forged.example.test].each do |url|
        _status, redirect = start_oidc_login(url)

        expect(redirect.to_s).to eq('/failure?message=invalid_host'), "expected #{url} to be refused"
      end
    end
  end

  context 'when Rails runs in development' do
    it 'leaves the allowed hosts unset, because development also accepts any IP address' do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('development'))
      OmniAuth.config.allowed_hosts = nil

      load_devise_initializer

      expect(OmniAuth.config.allowed_hosts).to be_nil
      _status, redirect = start_oidc_login('http://192.168.1.20:3000')
      expect(redirect.host).to eq('127.0.0.1')
    end
  end
end
