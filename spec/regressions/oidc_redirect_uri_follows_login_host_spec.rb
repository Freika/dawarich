# frozen_string_literal: true

require 'rails_helper'
require 'omniauth/strategies/openid_connect'

RSpec.describe 'OIDC redirect URI on several hosts' do
  let(:issuer) { 'https://auth.example.test' }
  let(:callback_path) { '/users/auth/openid_connect/callback' }
  let(:public_callback) { "https://dawarich.example.test#{callback_path}" }
  let(:signing_key) { OpenSSL::PKey::RSA.generate(2048) }
  let(:settings) do
    {
      'OIDC_CLIENT_ID' => 'synthetic-client', 'OIDC_CLIENT_SECRET' => 'synthetic-secret',
      'OIDC_ISSUER' => issuer, 'OIDC_HOST' => 'auth.example.test', 'OIDC_DISCOVERY' => 'false',
      'OIDC_JWKS_URI' => "#{issuer}/jwks",
      'APPLICATION_URL' => 'https://dawarich.example.test',
      'APPLICATION_HOSTS' => 'dawarich.example.test, maps.example.test, 192.168.1.0/24'
    }
  end
  let(:app) { ->(env) { [200, {}, [env.fetch('omniauth.auth').uid]] } }
  # One instance serves every request, as in the middleware stack.
  let(:strategy) do
    OmniAuth::Strategies::OpenIDConnect.new(app, OidcConfig.build(settings).merge(path_prefix: '/users/auth'))
  end

  before do
    allow(OmniAuth.config).to receive(:test_mode).and_return(false)
    stub_request(:get, "#{issuer}/jwks").to_return(
      headers: { 'Content-Type' => 'application/json' },
      body: { keys: [JSON::JWK.new(signing_key.public_key)] }.to_json
    )
    stub_request(:get, "#{issuer}/userinfo").to_return(
      headers: { 'Content-Type' => 'application/json' }, body: { sub: 'synthetic-user' }.to_json
    )
  end

  # Browsers leave the default port out of the Host header; MockRequest adds it.
  def call_strategy(base_url, path, session, headers, method: 'GET')
    env = Rack::MockRequest.env_for("#{base_url}#{path}", method:, 'rack.session' => session)
    strategy.call(env.merge('HTTP_HOST' => base_url.split('://').last).merge(headers))
  end

  def start_login(base_url, headers = {})
    session = {}
    _status, response_headers, =
      call_strategy(base_url, '/users/auth/openid_connect', session, headers, method: 'POST')
    query = URI.decode_www_form(URI(response_headers.fetch('location')).query).to_h

    { base_url:, headers:, session:, redirect_uri: query.fetch('redirect_uri'), state: query.fetch('state') }
  end

  # Returns the redirect URI that the token request repeats to the provider.
  def finish_login(login)
    stub_request(:post, "#{issuer}/token").to_return(
      headers: { 'Content-Type' => 'application/json' },
      body: { access_token: 'synthetic', token_type: 'Bearer', id_token: id_token(login[:session]) }.to_json
    )
    status, _headers, body = call_strategy(
      login[:base_url], "#{callback_path}?code=synthetic-code&state=#{login[:state]}", login[:session], login[:headers]
    )
    expect([status, body.join]).to eq([200, 'synthetic-user'])

    sent = nil
    expect(a_request(:post, "#{issuer}/token").with { |request| sent = request.body }).to have_been_made.at_least_once
    URI.decode_www_form(sent).to_h.fetch('redirect_uri')
  end

  def id_token(session)
    JSON::JWT.new(
      iss: issuer, sub: 'synthetic-user', aud: 'synthetic-client', iat: Time.now.to_i, exp: Time.now.to_i + 300,
      nonce: session.fetch('omniauth.nonce')
    ).sign(signing_key, :RS256).to_s
  end

  it 'returns to the address the login started on and repeats it in the token request' do
    login = start_login('http://192.168.1.10:3000')

    expect(login[:redirect_uri]).to eq("http://192.168.1.10:3000#{callback_path}")
    expect(finish_login(login)).to eq(login[:redirect_uri])
  end

  it 'uses https when a proxy ended TLS' do
    login = start_login('http://maps.example.test', 'HTTP_X_FORWARDED_PROTO' => 'https')

    expect(login[:redirect_uri]).to eq("https://maps.example.test#{callback_path}")
    expect(finish_login(login)).to eq(login[:redirect_uri])
  end

  it 'uses the host and port the proxy forwarded' do
    login = start_login(
      'http://192.168.1.10:3000',
      'HTTP_X_FORWARDED_HOST' => 'maps.example.test:8443', 'HTTP_X_FORWARDED_PROTO' => 'https'
    )

    expect(login[:redirect_uri]).to eq("https://maps.example.test:8443#{callback_path}")
  end

  it 'keeps APPLICATION_URL as it is on its own host, whatever scheme and port the app sees' do
    expect(start_login('http://dawarich.example.test:3000')[:redirect_uri]).to eq(public_callback)
    expect(start_login('http://DAWARICH.example.test')[:redirect_uri]).to eq(public_callback)
  end

  it 'ignores hosts outside APPLICATION_HOSTS, including forwarded ones' do
    expect(start_login('http://10.0.0.5:3000')[:redirect_uri]).to eq(public_callback)
    expect(
      start_login('http://192.168.1.10:3000', 'HTTP_X_FORWARDED_HOST' => 'forged.example.com')[:redirect_uri]
    ).to eq(public_callback)
    expect(
      start_login('http://10.0.0.5:3000', 'HTTP_FORWARDED' => 'host=maps.example.test')[:redirect_uri]
    ).to eq(public_callback)
  end

  it 'reads ports, IPv6 subnets and malformed subnets in APPLICATION_HOSTS as Rails does' do
    settings['APPLICATION_HOSTS'] = 'maps.example.test:8443, fd00::/8, 10.0.0.0/99'

    expect(start_login('https://maps.example.test:8443')[:redirect_uri])
      .to eq("https://maps.example.test:8443#{callback_path}")
    expect(start_login('http://[fd00::1]:3000')[:redirect_uri]).to eq("http://[fd00::1]:3000#{callback_path}")
    expect(start_login('https://maps.example.test:9443')[:redirect_uri]).to eq(public_callback)
    expect(start_login('http://10.0.0.1:3000')[:redirect_uri]).to eq(public_callback)
  end

  it 'never mixes up logins that run at the same time on different hosts' do
    local = start_login('http://192.168.1.10:3000')
    maps = start_login('https://maps.example.test')

    expect(start_login('https://dawarich.example.test')[:redirect_uri]).to eq(public_callback)
    expect(finish_login(local)).to eq("http://192.168.1.10:3000#{callback_path}")
    expect(finish_login(maps)).to eq("https://maps.example.test#{callback_path}")
    expect(strategy.options.client_options.redirect_uri).to eq(public_callback)
  end

  it 'includes the path the app is mounted under' do
    expect(start_login('http://192.168.1.10:3000', 'SCRIPT_NAME' => '/maps')[:redirect_uri])
      .to eq("http://192.168.1.10:3000/maps#{callback_path}")
  end

  it 'includes the relative URL root when the proxy strips it' do
    allow(Rails.application.config).to receive(:relative_url_root).and_return('/maps')

    expect(start_login('http://192.168.1.10:3000')[:redirect_uri])
      .to eq("http://192.168.1.10:3000/maps#{callback_path}")
  end

  [nil, ''].each do |application_hosts|
    context "when APPLICATION_HOSTS is #{application_hosts.inspect}" do
      let(:settings) { super().merge('APPLICATION_HOSTS' => application_hosts).compact }

      it 'keeps APPLICATION_URL' do
        expect(start_login('http://localhost:3000')[:redirect_uri]).to eq(public_callback)
        expect(start_login('https://maps.example.test')[:redirect_uri]).to eq(public_callback)
      end
    end
  end

  context 'when APPLICATION_HOSTS is the Compose default' do
    let(:settings) { super().merge('APPLICATION_HOSTS' => 'localhost,::1,127.0.0.1') }

    it 'keeps the public APPLICATION_URL for loopback hosts' do
      %w[http://localhost:3000 http://127.0.0.1:3000].each do |url|
        expect(start_login(url)[:redirect_uri]).to eq(public_callback)
      end
    end

    it 'follows the port of a local installation without APPLICATION_URL' do
      settings.delete('APPLICATION_URL')

      expect(start_login('http://localhost:8080')[:redirect_uri]).to eq("http://localhost:8080#{callback_path}")
    end
  end

  context 'with an explicit OIDC_REDIRECT_URI' do
    let(:settings) { super().merge('OIDC_REDIRECT_URI' => 'https://sso.example.test/callback') }

    it 'always uses it' do
      login = start_login('http://192.168.1.10:3000')

      expect(login[:redirect_uri]).to eq('https://sso.example.test/callback')
      expect(finish_login(login)).to eq('https://sso.example.test/callback')
    end
  end
end
