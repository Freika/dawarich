# frozen_string_literal: true

require 'swagger_helper'

describe 'Immich Enrich API', type: :request do
  let(:user) do
    u = create(:user)
    settings = u.settings.merge('immich_url' => 'https://immich.example.com', 'immich_api_key' => 'secret')
    u.update_column(:settings, settings)
    u
  end
  let(:Authorization) { "Bearer #{user.api_key}" }

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
  end

  path '/api/v1/immich/enrich/scan' do
    post 'Scans Immich for photos missing geodata' do
      tags 'Immich'
      description 'Queues one scan per user. Poll GET /api/v1/immich/enrich/scan/{scan_id} for results. ' \
                  'Use a shorter date range if a scan exceeds its limits.'
      consumes 'application/json'
      produces 'application/json'
      security [{ bearer_auth: [] }]
      parameter name: :start_date, in: :query, type: :string, required: false,
                description: 'Earliest photo capture date (ISO 8601)'
      parameter name: :end_date, in: :query, type: :string, required: false,
                description: 'Latest photo capture date (ISO 8601)'
      parameter name: :tolerance, in: :query, type: :integer, required: false,
                description: 'Match tolerance in seconds. Defaults to 1800 (30 min).'

      response '202', 'scan queued' do
        schema type: :object, required: ['scan_id'], properties: { scan_id: { type: :string } }

        before { allow(Immich::EnrichScanJob).to receive(:start).and_return('scan-1') }

        run_test!
      end

      response '400', 'scan parameter longer than 64 bytes' do
        let(:start_date) { '0' * 65 }

        run_test!
      end

      response '503', 'scan could not be queued' do
        before { allow(Immich::EnrichScanJob).to receive(:start).and_raise(ActiveJob::EnqueueError) }

        run_test!
      end

      response '429', 'scan already in progress' do
        before { allow(Immich::EnrichScanJob).to receive(:start).and_return(nil) }

        run_test!
      end

      response '401', 'unauthorized' do
        let(:Authorization) { 'Bearer invalid' }

        run_test!
      end
    end
  end

  path '/api/v1/immich/enrich/scan/{scan_id}' do
    get 'Returns the status or results of an Immich scan' do
      tags 'Immich'
      description 'Only the latest completed result is retained, for up to two minutes. ' \
                  'Check error before using matches.'
      produces 'application/json'
      security [{ bearer_auth: [] }]
      parameter name: :scan_id, in: :path, type: :string, required: true
      let(:scan_id) { 'scan-1' }

      response '202', 'scan pending' do
        before { allow(Immich::EnrichScanJob).to receive(:status).and_return(:pending) }

        run_test!
      end

      response '404', 'scan not found or expired' do
        before { allow(Immich::EnrichScanJob).to receive(:status).and_return(nil) }

        run_test!
      end

      response '200', 'scan completed' do
        schema type: :object,
               properties: {
                 matches: { type: :array, items: { type: :object } },
                 total_without_geodata: { type: :integer },
                 total_matched: { type: :integer },
                 error: { type: :string, nullable: true },
                 error_code: { type: :string, enum: ['limit_reached'] }
               }

        before do
          allow(Immich::EnrichScanJob).to receive(:status).and_return(
            matches: [], total_without_geodata: 0, total_matched: 0
          )
        end

        run_test!
      end

      response '401', 'unauthorized' do
        let(:Authorization) { 'Bearer invalid' }

        run_test!
      end
    end
  end

  path '/api/v1/immich/enrich' do
    post 'Writes location data back to Immich photos' do
      tags 'Immich'
      description 'Pushes latitude/longitude updates for the supplied Immich asset IDs back to the ' \
                  "user's Immich instance. Accepted updates are returned as pending; " \
                  'background verification reports saved coordinates or actionable warnings through notifications.'
      consumes 'application/json'
      produces 'application/json'
      security [{ bearer_auth: [] }]
      parameter name: :payload, in: :body, schema: {
        type: :object,
        properties: {
          assets: {
            type: :array,
            description: 'List of assets to enrich',
            items: {
              type: :object,
              properties: {
                immich_asset_id: { type: :string },
                latitude: { type: :number },
                longitude: { type: :number }
              },
              required: %w[immich_asset_id latitude longitude]
            }
          }
        },
        required: %w[assets]
      }

      response '200', 'updates submitted' do
        schema type: :object, additionalProperties: true

        let(:payload) do
          { assets: [{ immich_asset_id: 'abc-123', latitude: 52.52, longitude: 13.405 }] }
        end

        before do
          allow_any_instance_of(Immich::EnrichPhotos).to receive(:call).and_return(
            enriched: 0, pending: 1, failed: 0, errors: []
          )
        end

        run_test!
      end

      response '401', 'unauthorized' do
        let(:Authorization) { 'Bearer invalid' }
        let(:payload) { { assets: [] } }

        run_test!
      end
    end
  end
end
