# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Location source credentials', type: :request do
  let(:settings) do
    { 'geopulse_url' => 'https://geopulse.test', 'geopulse_api_key' => 'old-key',
      'geopulse_enabled' => true, 'geopulse_source_id' => 'original' }
  end
  let(:user) { create(:user, settings:) }

  before { sign_in user }

  def submit(action, token)
    draft = { geopulse_url: settings['geopulse_url'], geopulse_api_key: token, geopulse_enabled: '1' }
    patch settings_integrations_path, params: { service: 'geopulse', connection_action: action, settings: draft }
  end

  it 'requires re-entry of a tested replacement token without revealing either credential' do
    stub_request(:get,
                 %r{geopulse.test/api/v1/gps/points}).to_return(body: { items: [], page: 1, totalPages: 0 }.to_json)
    submit('test', 'replacement-key')
    expect(response.body).to include('data-outcome="tested_ok"')
    expect(response.body).not_to include('replacement-key', 'old-key')
    expect(Nokogiri::HTML(response.body).at_css('input[name="settings[geopulse_api_key]"][required]')).to be_present
  end

  it 'preserves a concurrent credential rotation while waiting for the remote service' do
    rotated = settings.merge('geopulse_api_key' => 'rotated', 'geopulse_source_id' => 'next')
    stub_request(:get, %r{geopulse.test/api/v1/gps/points}).to_return do
      User.find(user.id).update!(settings: rotated)
      { body: { items: [], page: 1, totalPages: 0 }.to_json }
    end
    submit('save_and_test', '')
    expect(user.reload.settings).to include(rotated)
    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'does not restore disconnected credentials when a slow connection test finishes' do
    stub_request(:get, %r{geopulse.test/api/v1/gps/points}).to_return do
      User.find(user.id).update!(settings: { 'locale' => 'en' })
      { body: { items: [], page: 1, totalPages: 0 }.to_json }
    end
    submit('save_and_test', '')
    expect(user.reload.settings.keys.grep(/^geopulse_/)).to be_empty
    expect(response).to have_http_status(:unprocessable_content)
  end
end
