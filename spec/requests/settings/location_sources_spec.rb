# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Location API integrations', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:url) { "https://#{service}.test/prefix" }
  let(:fields) { { "#{service}_url" => url, "#{service}_api_key" => 'synthetic-token', "#{service}_enabled" => '1' } }

  before { sign_in user }

  def submit(action, draft = fields, **options)
    patch settings_integrations_path,
          params: { service:, connection_action: action, settings: draft, **options }
  end

  %w[geopulse reitti].each do |provider|
    context provider do
      let(:service) { provider }

      it 'shows a token field, keeps secrets out of the form and archives, and never forwards them to another URL' do
        submit('save')
        follow_redirect!
        expect(response.body).to include("settings[#{service}_api_key]", 'value="history"')
        expect(response.body).not_to include('synthetic-token')
        expect(Users::IntegrationSettingKeys.redact(user.reload.settings).values).not_to include('synthetic-token')
        empty = fields.merge("#{service}_api_key" => '')
        submit('save', empty)
        expect(user.reload.settings["#{service}_api_key"]).to eq('synthetic-token')
        submit('test', empty.merge("#{service}_url" => 'https://other.test'))
        expect(response).to have_http_status(:unprocessable_content)
        expect(WebMock).not_to have_requested(:get, /other.test/)
      end

      it 'replaces the cursor on a token change and disconnects only that service' do
        user.update!(settings: { 'owntracks_recorder_device' => 'phone' })
        submit('save')
        first = user.reload.settings["#{service}_source_id"]
        expect(first).to be_present
        submit('save', fields.merge("#{service}_api_key" => 'different'))
        expect(user.reload.settings["#{service}_source_id"]).not_to eq(first)
        submit('disconnect')
        expect(user.reload.settings.keys.grep(/\A#{service}_/)).to be_empty
        expect(user.settings['owntracks_recorder_device']).to eq('phone')
      end
    end
  end

  context 'GeoPulse' do
    let(:service) { 'geopulse' }
    let(:row) do
      { timestamp: '2026-03-01T10:00:00Z', coordinates: { lat: 50.1, lng: 8.2 },
        accuracy: 5.2, altitude: 72.5, velocity: 36.0, battery: 84.0 }
    end

    def stub_page(items, page: 1, total: 1, size: 1000, **range)
      stub_request(:get, "#{url}/api/v1/gps/points")
        .with(headers: { 'X-API-Key' => 'synthetic-token' },
              query: { page:, size:, sortBy: 'timestamp', sortDirection: 'asc', **range })
        .to_return(body: { items:, page:, totalPages: total }.to_json)
    end

    it 'checks access, discovers the first month and reads every page without duplicating history' do
      travel_to(Time.utc(2026, 3, 10)) do
        stub_page([row], size: 1)
        submit('save_and_test')
        expect(user.reload.settings['geopulse_connection_status']).to eq('ok')
        range = { from: '2026-03-01T00:00:00Z', to: '2026-03-10T00:00:00Z' }
        stub_page([row], total: 2, **range)
        stub_page([row.merge(timestamp: '2026-03-02T10:00:00Z')], page: 2, total: 2, **range)
        2.times { perform_enqueued_jobs(only: Integrations::LocationSyncJob) { submit('history') } }
        expect(user.points.count).to eq(2)
        point = user.points.first
        expect(point.velocity.to_f).to eq(10)
        expect(point.battery).to eq(84)
        expect(point.lon).to be_within(0.00001).of(8.2)
        expect(user.reload.settings['geopulse_history_status']).to eq('ok')
      end
    end

    it 'recovers a delayed fix and does not broadcast a previously seen position twice' do
      travel_to(Time.utc(2026, 3, 1, 10, 5)) do
        submit('save')
        stub_page([row], from: '2026-03-01T09:55:00Z', to: '2026-03-01T10:05:00Z')
        Integrations::LocationSyncJob.perform_now(user.id, service)
        expect(user.points.count).to eq(1)
      end
      travel_to(Time.utc(2026, 3, 1, 10, 15)) do
        stub_page([row.merge(timestamp: '2026-03-01T09:33:00Z'), row],
                  from: '2026-03-01T09:05:00Z', to: '2026-03-01T10:15:00Z')
        expect(Points::LiveBroadcaster).not_to receive(:new)
        expect { Integrations::LocationSyncJob.perform_now(user.id, service) }.to change { user.points.count }.by(1)
      end
    end

    it 'leaves the poll cursor intact when pagination stops making progress' do
      travel_to(Time.utc(2026, 3, 1, 10, 5)) do
        submit('save')
        range = { from: '2026-03-01T09:55:00Z', to: '2026-03-01T10:05:00Z' }
        stub_page([row], total: 2, **range)
        stub_page([], page: 2, total: 3, **range)
        expect { Integrations::LocationSyncJob.perform_now(user.id, service) }
          .to have_enqueued_job(Integrations::LocationSyncJob)
        expect(user.reload.settings['geopulse_last_synced_at']).to be_nil
      end
    end
  end

  context 'Reitti' do
    let(:service) { 'reitti' }

    def feature(timestamp)
      { type: 'Feature', properties: { timestamp:, accuracy: 3.0, device: 42 },
        geometry: { type: 'Point', coordinates: [13.2, 52.3, 46.5] } }
    end

    def stub_export(start, finish, features, **query)
      stub_request(:get, "#{url}/api/v1/geojson/export")
        .with(headers: { 'X-API-TOKEN' => 'synthetic-token' }, query: { start:, end: finish, **query })
        .to_return(body: { type: 'FeatureCollection', features: }.to_json)
    end

    it 'pulls only the requested UTC window across midnight using the token device' do
      travel_to(Time.utc(2026, 3, 2, 0, 5)) do
        stub_export('2026-03-01', '2026-03-02', [feature('2026-03-01T12:00:00Z'), feature('2026-03-01T23:59:59Z')])
        stub_export('2026-03-02', '2026-03-03', [feature('2026-03-02T00:00:00Z'), feature('invalid')])
        submit('save_and_test')
        expect(user.reload.settings['reitti_connection_status']).to eq('ok')
        Integrations::LocationSyncJob.perform_now(user.id, service)
        expect(user.points.order(:timestamp).pluck(:timestamp)).to eq([Time.utc(2026, 3, 2).to_i - 1,
                                                                       Time.utc(2026, 3, 2).to_i])
        expect(user.points.first.altitude.to_f).to eq(46.5)
        expect(user.points.first.tracker_id).to eq('reitti-42')
        expect(user.reload.settings['reitti_last_synced_at']).to eq('2026-03-02T00:05:00Z')
      end
    end

    it 'validates the start date and imports a partial first month for the selected device' do
      travel_to(Time.utc(2026, 4, 1, 10)) do
        submit('save', fields.merge('reitti_device' => '42'))
        submit('history', {}, start_date: '2026-05-01')
        expect(response).to have_http_status(:unprocessable_content)
        stub_export('2026-03-31', '2026-04-01', [feature('2026-03-31T12:00:00Z')], device: 42)
        stub_export('2026-04-01', '2026-04-02', [feature('2026-04-01T06:00:00Z')], device: 42)
        perform_enqueued_jobs(only: Integrations::LocationSyncJob) do
          submit('history', {}, start_date: '2026-03-31')
        end
        expect(user.points.count).to eq(2)
        expect(user.reload.settings['reitti_history_status']).to eq('ok')
      end
    end
  end
end
