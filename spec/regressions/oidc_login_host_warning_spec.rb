# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'OIDC login with configured application hosts' do
  let(:oidc_environment) do
    {
      'APPLICATION_HOSTS' => 'dawarich.example.test, mobile.example.test',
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

  around do |example|
    original_environment = ENV.to_h.slice(*oidc_environment.keys)
    original_providers = Devise.omniauth_configs.dup
    original_allowed_hosts = OmniAuth.config.allowed_hosts
    original_full_host = OmniAuth.config.full_host
    ENV.update(oidc_environment)

    example.run
  ensure
    oidc_environment.each_key { |key| ENV.delete(key) }
    ENV.update(original_environment)
    Devise.omniauth_configs.replace(original_providers)
    OmniAuth.config.allowed_hosts = original_allowed_hosts
    OmniAuth.config.full_host = original_full_host
  end

  it 'redirects to the OIDC provider without warning about an untrusted request host' do
    stub_const('SELF_HOSTED', true)
    # Re-read the application initializer with synthetic OIDC settings.
    # Warden is already configured by Rails boot and needs no additional hooks.
    allow(Devise).to receive(:warden)
    load Rails.root.join('config/initializers/devise.rb')

    # The suite normally bypasses the real request phase with OmniAuth mocks.
    allow(OmniAuth.config).to receive(:test_mode).and_return(false)
    log_output = StringIO.new
    allow(OmniAuth).to receive(:logger).and_return(Logger.new(log_output, level: Logger::WARN))

    provider = Devise.omniauth_configs.fetch(:openid_connect)
    strategy = provider.strategy_class.new(->(_env) { [404, {}, []] }, *provider.args)
    request = Rack::MockRequest.env_for(
      "https://dawarich.example.test#{OmniAuth.config.path_prefix}/openid_connect",
      method: 'POST', 'rack.session' => {}
    )

    status, headers, = strategy.call(request)

    expect(status).to eq(302)
    redirect = URI.parse(headers.fetch('location'))
    expect(redirect.host).to eq('127.0.0.1')
    expect(redirect.path).to eq('/synthetic-oidc/authorize')
    expect(URI.decode_www_form(redirect.query).to_h).to include(
      'client_id' => 'synthetic-client',
      'redirect_uri' => oidc_environment.fetch('OIDC_REDIRECT_URI')
    )
    expect(log_output.string).to eq('')
  end
end
