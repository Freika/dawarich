# frozen_string_literal: true

require 'rails_helper'

# The web app calls the API with the browser's sign-in session instead of the
# user's API key, so the key never has to be rendered into the page. External
# clients keep authenticating with the key.
RSpec.describe 'API session authentication', type: :request do
  let(:user) { create(:user) }

  around do |example|
    forgery_protection = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = forgery_protection
  end

  def csrf_token
    get stats_path
    follow_redirect! while response.redirect?
    response.body[/<meta name="csrf-token" content="([^"]+)"/, 1].tap do |token|
      raise 'csrf-token meta tag not rendered' if token.blank?
    end
  end

  def update_settings(headers = {})
    patch '/api/v1/settings', params: { settings: { route_opacity: 0.42 } }, headers:, as: :json
  end

  context 'with a signed-in session and no API key' do
    before { sign_in user }

    it 'serves reads' do
      get '/api/v1/settings'

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['status']).to eq('success')
      expect(response.headers['X-Dawarich-Response']).to include('authenticated')
    end

    it 'accepts a write that carries the CSRF token' do
      update_settings('X-CSRF-Token' => csrf_token)

      expect(response).to have_http_status(:ok)
      expect(user.reload.safe_settings.route_opacity.to_f).to eq(0.42)
    end

    it 'rejects a write without the CSRF token and changes nothing' do
      update_settings

      expect(response).to have_http_status(:unauthorized)
      expect(user.reload.safe_settings.route_opacity.to_f).not_to eq(0.42)
    end

    it 'rejects a write with a forged CSRF token' do
      update_settings('X-CSRF-Token' => 'forged')

      expect(response).to have_http_status(:unauthorized)
    end

    # A reverse proxy that doesn't pass the original host or scheme makes the
    # browser's Origin differ from what Rails sees, so every write from the web
    # app is refused. The log has to say why, or the 401 looks like a lost session.
    it 'logs why a signed-in write was refused' do
      token = csrf_token
      allow(Rails.logger).to receive(:warn)

      update_settings('X-CSRF-Token' => token, 'Origin' => 'https://dawarich.example.com')

      expect(response).to have_http_status(:unauthorized)
      expect(Rails.logger).to have_received(:warn).with(
        a_string_including("HTTP Origin header (https://dawarich.example.com) didn't match")
      )
    end

    it 'does not fall back to the session when a wrong API key is sent' do
      get '/api/v1/settings', headers: { 'Authorization' => 'Bearer wrong-key' }

      expect(response).to have_http_status(:unauthorized)
    end

    it 'authenticates as the key owner when a key is sent' do
      other = create(:user)
      get '/api/v1/users/me', headers: { 'Authorization' => "Bearer #{other.api_key}" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig('user', 'email')).to eq(other.email)
    end

    # A tab left open across a sign-in switch or a key rotation still asks for
    # URLs built for another cache scope. They are served, but never cached, so
    # the browser can't hand one account's tiles to another.
    let(:tile_range) { { start_at: '2024-01-01T00:00:00Z', end_at: '2024-01-02T00:00:00Z' } }

    it 'serves a tile URL built for another cache scope without caching it' do
      get '/api/v1/tiles/points/0/0/0.mvt', params: tile_range.merge(u: create(:user).client_cache_scope)

      expect(response).to have_http_status(:no_content)
      expect(response.headers['Cache-Control']).to include('no-store')
    end

    it 'caches a tile URL built for its own cache scope' do
      get '/api/v1/tiles/points/0/0/0.mvt', params: tile_range.merge(u: user.client_cache_scope)

      expect(response).to have_http_status(:no_content)
      expect(response.headers['Cache-Control']).to include('max-age=300', 'private')
    end

    it 'does not cache a session tile URL that names no cache scope' do
      get '/api/v1/tiles/points/0/0/0.mvt', params: tile_range

      expect(response.headers['Cache-Control']).to include('no-store')
    end

    it 'still caches a key client tile URL without a cache scope' do
      get '/api/v1/tiles/points/0/0/0.mvt', params: tile_range,
                                            headers: { 'Authorization' => "Bearer #{user.api_key}" }

      expect(response.headers['Cache-Control']).to include('max-age=300', 'private')
    end

    it 'keeps the MCP endpoint key-only' do
      post '/api/v1/mcp', params: { jsonrpc: '2.0', id: 1, method: 'tools/list' }, as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end

  context 'with an API key and no session' do
    it 'accepts a write without a CSRF token' do
      update_settings('Authorization' => "Bearer #{user.api_key}")

      expect(response).to have_http_status(:ok)
      expect(user.reload.safe_settings.route_opacity.to_f).to eq(0.42)
    end

    it 'does not check the Origin of a key client' do
      allow(Rails.logger).to receive(:warn)

      update_settings('Authorization' => "Bearer #{user.api_key}", 'Origin' => 'https://elsewhere.example.com')

      expect(response).to have_http_status(:ok)
      expect(Rails.logger).not_to have_received(:warn).with(a_string_including('Origin header'))
    end
  end

  context 'without a session or an API key' do
    it 'rejects reads' do
      get '/api/v1/settings'

      expect(response).to have_http_status(:unauthorized)
    end

    it 'does not log a refused anonymous write' do
      allow(Rails.logger).to receive(:warn)

      update_settings('Origin' => 'https://elsewhere.example.com')

      expect(response).to have_http_status(:unauthorized)
      expect(Rails.logger).not_to have_received(:warn).with(a_string_including('Origin header'))
    end
  end

  context 'when the signed-in user is not in good standing' do
    before do
      user.update_columns(status: User.statuses[:inactive])
      sign_in user
    end

    it 'applies the same active-account check as key clients' do
      update_settings('X-CSRF-Token' => csrf_token)

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
