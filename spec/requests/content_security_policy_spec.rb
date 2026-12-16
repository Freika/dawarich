# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Content Security Policy', type: :request do
  let(:header) { 'Content-Security-Policy-Report-Only' }

  it 'reports violations on sign-in and map pages with a fresh importmap nonce per response' do
    user = create(:user, :admin)
    get new_user_session_path
    first = importmap_nonce
    sign_in user
    get map_v2_path
    expect(importmap_nonce).not_to eq(first)
    expect(response.headers[header]).to include("connect-src 'self' https://tyles.dwri.xyz https://protomaps.github.io")
  end

  it 'keeps reports under the application mount when sharing a host' do
    sign_in create(:user)
    get map_v2_path, env: { 'SCRIPT_NAME' => '/maps' }
    expect(response.headers[header]).to include('report-uri /maps/csp-reports')
  end

  it 'uses the configured prefix if a proxy strips it from the request' do
    sign_in create(:user)
    path = map_v2_path
    allow(Rails.application.config).to receive(:relative_url_root).and_return('/tracker/')
    get path
    expect(response).to have_http_status(:ok)
    expect(response.headers[header]).to include('report-uri /tracker/csp-reports')
  end

  it 'retains the enforced policy on the script-free credential page' do
    sign_in create(:user)
    get settings_api_key_path

    expect(response.headers['Content-Security-Policy']).to include("default-src 'none'")
    expect(response.headers[header]).to be_nil
  end

  it 'keeps the document policy off API responses' do
    get '/api/v1/health'
    expect(response).to have_http_status(:ok)
    expect(response.headers[header]).to be_nil
  end

  def importmap_nonce
    expect(response).to have_http_status(:ok)
    expect(response.headers['Content-Security-Policy']).to be_nil
    nonce = Nokogiri::HTML(response.body).at_css('script[type="importmap"]')['nonce']
    expect(nonce).to be_present
    expect(response.headers[header]).to include("default-src 'self'", "script-src 'self' 'nonce-#{nonce}'",
                                                "object-src 'none'", "connect-src 'self'", 'report-uri /csp-reports')
    nonce
  end

  describe 'POST /csp-reports' do
    include ActiveSupport::Testing::TimeHelpers

    let(:counter) { Yabeda.dawarich_csp.violations_total }

    def submit(body, type = 'application/csp-report')
      post '/csp-reports', params: body, headers: { 'CONTENT_TYPE' => type }
    end

    it 'counts just the effective directive from an anonymous browser report' do
      report = { 'effective-directive' => 'script-src-elem', 'document-uri' => 'https://example.test/private',
                 'blocked-uri' => 'https://cdn.example.test/script.js' }
      expect { submit({ 'csp-report' => report }.to_json) }
        .to increment_yabeda_counter(counter).with_tags(directive: 'script-src-elem')
      expect(response).to have_http_status(:no_content)
      expect(response.body).to be_empty
    end

    it 'ignores unknown labels and invalid report shapes' do
      expect(counter).not_to receive(:increment)
      [nil, [], { 'csp-report' => [] }, { 'csp-report' => { 'effective-directive' => 'private-url' } }].each do |data|
        submit(data.to_json)
        expect(response).to have_http_status(:no_content)
      end
    end

    it 'throttles repeated browser reports on Cloud' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      allow(Rack::Attack).to receive(:enabled).and_return(true)
      cache = Rack::Attack::Cache.new(store: ActiveSupport::Cache::MemoryStore.new)
      allow(Rack::Attack).to receive(:cache).and_return(cache)

      freeze_time do
        120.times { submit('{}') }
        expect(response).to have_http_status(:no_content)
        submit('{}')
        expect(response).to have_http_status(:too_many_requests)
      end
    end

    it 'rejects malformed, oversized and unrelated payloads' do
      submit('{')
      expect(response).to have_http_status(:bad_request)
      submit('x' * (16.kilobytes + 1))
      expect(response.status).to eq(413)
      submit('{}', 'application/json')
      expect(response).to have_http_status(:unsupported_media_type)
    end
  end
end
