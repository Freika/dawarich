# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Immich::Enrich', type: :request do
  let(:user) do
    create(:user, settings: { 'immich_url' => 'http://immich.app', 'immich_api_key' => '123456' })
  end

  let(:empty_page_body) do
    { 'assets' => { 'total' => 0, 'count' => 0, 'items' => [] } }.to_json
  end

  describe 'POST /api/v1/immich/enrich/scan' do
    let(:scan_params) do
      { start_date: '2024-01-15', end_date: '2024-01-16', tolerance: 1800 }
    end

    let(:immich_response_body) do
      {
        'assets' => {
          'total' => 1, 'count' => 1,
          'items' => [
            {
              'id' => 'asset-1',
              'originalFileName' => 'IMG_001.jpg',
              'localDateTime' => '2024-01-15T10:23:00.000Z',
              'exifInfo' => {
                'dateTimeOriginal' => '2024-01-15T10:23:00.000Z',
                'latitude' => nil, 'longitude' => nil
              }
            }
          ]
        }
      }.to_json
    end

    before do
      stub_request(:post, 'http://immich.app/api/search/metadata')
        .to_return(
          { status: 200, body: immich_response_body, headers: { 'content-type' => 'application/json' } },
          { status: 200, body: empty_page_body, headers: { 'content-type' => 'application/json' } }
        )
    end

    context 'when authenticated' do
      let!(:point) do
        create(:point, user:,
               latitude: 52.52, longitude: 13.405,
               lonlat: 'POINT(13.405 52.52)',
               timestamp: Time.utc(2024, 1, 15, 10, 25).to_i)
      end

      def start_scan
        post '/api/v1/immich/enrich/scan', params: scan_params.merge(api_key: user.api_key)
        expect(response).to have_http_status(:accepted)
        "/api/v1/immich/enrich/scan/#{response.parsed_body.fetch('scan_id')}"
      end

      it 'releases the slot after a failed scan and returns a safe error' do
        allow(Immich::EnrichScan).to receive(:new).and_raise(StandardError, 'internal detail')
        path = start_scan
        perform_enqueued_jobs(only: Immich::EnrichScanJob)
        get path, params: { api_key: user.api_key }
        message = I18n.t('services.immich.enrich_scan.failed_to_fetch_photos_from_immich')
        expect(response.parsed_body['error']).to eq(message)
        start_scan
        perform_enqueued_jobs(only: Immich::EnrichScanJob)
      end

      it 'ignores expired jobs without releasing a newer scan' do
        path = start_scan
        Sidekiq.redis { |redis| redis.del(Immich::EnrichScanJob.key(user.id)) }
        replacement = start_scan
        perform_enqueued_jobs(only: Immich::EnrichScanJob)
        get path, params: { api_key: user.api_key }
        expect(response).to have_http_status(:not_found)
        get replacement, params: { api_key: user.api_key }
        expect(response.parsed_body['total_matched']).to eq(1)
        expect(WebMock).to have_requested(:post, 'http://immich.app/api/search/metadata').twice
      end

      it 'queues a single scan and returns results only to the requesting user' do
        other = create(:user)
        path = start_scan
        expect(WebMock).not_to have_requested(:post, 'http://immich.app/api/search/metadata')
        get path, params: { api_key: user.api_key }
        expect(response).to have_http_status(:accepted)
        get path, params: { api_key: other.api_key }
        expect(response).to have_http_status(:not_found)

        expect do
          post '/api/v1/immich/enrich/scan', params: scan_params.merge(api_key: user.api_key)
        end.not_to have_enqueued_job(Immich::EnrichScanJob)
        expect(response).to have_http_status(:too_many_requests)

        perform_enqueued_jobs(only: Immich::EnrichScanJob)
        get path, params: { api_key: other.api_key }
        expect(response).to have_http_status(:not_found)
        get path, params: { api_key: user.api_key }
        expect(response.headers['Cache-Control']).to include('no-store')
        expect(response).to have_http_status(:ok)
        body = response.parsed_body
        expect(body['total_without_geodata']).to eq(1)
        expect(body['total_matched']).to eq(1)
        expect(body['matches'].first['immich_asset_id']).to eq('asset-1')
      end
    end

    context 'when not authenticated' do
      it 'returns unauthorized' do
        post '/api/v1/immich/enrich/scan', params: scan_params

        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  describe 'POST /api/v1/immich/enrich' do
    let(:enrich_params) do
      {
        assets: [
          { immich_asset_id: 'uuid-1', latitude: 52.52, longitude: 13.405 }
        ]
      }
    end

    before do
      stub_request(:put, 'http://immich.app/api/assets/uuid-1')
        .to_return(status: 200, body: '{}', headers: { 'content-type' => 'application/json' })
    end

    context 'when authenticated' do
      it 'enriches photos and returns results' do
        post '/api/v1/immich/enrich',
             params: enrich_params.merge(api_key: user.api_key),
             as: :json

        expect(response).to have_http_status(:ok)
        body = response.parsed_body
        expect(body['enriched']).to eq(0)
        expect(body['pending']).to eq(1)
        expect(body['failed']).to eq(0)
      end
    end

    context 'when not authenticated' do
      it 'returns unauthorized' do
        post '/api/v1/immich/enrich', params: enrich_params, as: :json

        expect(response).to have_http_status(:unauthorized)
      end
    end
  end
end
