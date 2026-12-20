# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'OwnTracks Recorder settings', type: :request do
  let(:user) { create(:user) }
  let(:url) { 'https://recorder.test/owntracks' }
  let(:fields) do
    { 'owntracks_recorder_url' => url, 'owntracks_recorder_username' => 'alex',
      'owntracks_recorder_device' => 'phone', 'owntracks_recorder_enabled' => '1',
      'owntracks_recorder_auth_username' => 'proxy', 'owntracks_recorder_password' => 'synthetic-password' }
  end

  before { sign_in user }

  def submit(action, draft = fields)
    patch settings_integrations_path,
          params: { service: 'owntracks_recorder', connection_action: action, settings: draft }
  end

  def stub_connection
    source = { user: 'alex', device: 'phone' }
    stub_request(:get, "#{url}/api/0/list")
      .with(query: source, basic_auth: %w[proxy synthetic-password]).to_return(body: '{"results":[]}')
    stub_request(:get, "#{url}/api/0/locations")
      .with(query: source.merge(limit: 1), basic_auth: %w[proxy synthetic-password]).to_return(body: '{"data":[]}')
  end

  it 'shows the new integration with no history action before saving' do
    get settings_integrations_path(service: 'owntracks_recorder')
    expect(response.body).to include('data-testid="integration-owntracks_recorder"', 'OwnTracks Recorder',
                                     'settings[owntracks_recorder_device]', 'every 10 minutes')
    expect(response.body).not_to include('value="history"')
  end

  it 'tests the entered configuration without saving it or reflecting the password' do
    stub_connection
    original = user.settings.deep_dup
    submit('test')
    expect(user.reload.settings).to eq(original)
    expect(response.body).to include('data-outcome="tested_ok"', 'value="phone"')
    expect(response.body).not_to include('synthetic-password', 'value="history"')
  end

  it 'saves and tests the source, preserving the password only for the same endpoint and HTTP login' do
    stub_connection
    submit('save_and_test', fields.merge('immich_url' => 'https://unrelated.test'))
    expect(user.reload.settings).to include('owntracks_recorder_enabled' => true,
                                            'owntracks_recorder_connection_status' => 'ok')
    expect(user.settings['immich_url']).to be_nil
    follow_redirect!
    expect(response.body).to include('value="history"', 'data-outcome="saved_ok"')
    expect(response.body).not_to include('synthetic-password')

    blank = fields.merge('owntracks_recorder_password' => '')
    submit('save_and_test', blank)
    expect(user.reload.settings['owntracks_recorder_password']).to eq('synthetic-password')
    submit('test', blank.merge('owntracks_recorder_url' => 'https://other.test'))
    expect(response).to have_http_status(:unprocessable_content)
    expect(WebMock).not_to have_requested(:get, /other.test/)
  end

  it 'invalidates checkpoints and pending history on device changes without connecting on save' do
    user.update!(settings: fields.merge('owntracks_recorder_sync_from' => 1,
                                        'owntracks_recorder_last_synced_at' => Time.current.iso8601,
                                        'owntracks_recorder_history_id' => 'old'))
    submit('save', fields.merge('owntracks_recorder_device' => 'tablet', 'owntracks_recorder_enabled' => '0'))
    expect(user.reload.settings).to include('owntracks_recorder_last_synced_at' => nil,
                                            'owntracks_recorder_history_id' => nil,
                                            'owntracks_recorder_enabled' => false)
    expect(user.settings['owntracks_recorder_sync_from']).to be > 1
    expect(WebMock).not_to have_requested(:get, /recorder.test/)
  end

  it 'blocks unsafe addresses, embedded credentials and missing source fields' do
    [{ 'owntracks_recorder_url' => 'http://169.254.169.254' },
     { 'owntracks_recorder_url' => 'https://username:secret@recorder.test' },
     { 'owntracks_recorder_device' => '' }].each do |change|
      submit('save_and_test', fields.merge(change))
      expect(response).to have_http_status(:unprocessable_content)
    end
    expect(user.reload.settings).not_to have_key('owntracks_recorder_url')
  end

  it 'queues the saved device only, then removes all connection state on disconnect' do
    submit('history', {})
    expect(response).to have_http_status(:unprocessable_content)
    submit('save')
    expect { submit('history', {}) }.to have_enqueued_job(Integrations::LocationSyncJob)
      .with(user.id, 'owntracks_recorder', kind_of(String))
    expect(user.reload.settings['owntracks_recorder_history_status']).to eq('running')
    submit('disconnect', {})
    expect(user.reload.settings.keys.grep(/\Aowntracks_recorder_/)).to be_empty
    expect(user.settings['route_opacity']).to eq(60)
  end

  it 'excludes the password from archives and recognizes recorder keys on restore' do
    expect(Users::IntegrationSettingKeys.redact(fields).values).not_to include('synthetic-password')
    expect(fields.keys).to all(satisfy { |key| Users::IntegrationSettingKeys.connection_key?(key) })
  end
end
