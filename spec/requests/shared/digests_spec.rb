# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Shared::Digests', type: :request do
  context 'public sharing' do
    let(:user) { create(:user) }
    let(:digest) { create(:users_digest, :with_sharing_enabled, user:, year: 2024) }

    describe 'GET /shared/digest/:uuid' do
      context 'with valid sharing UUID' do
        it 'renders the public year view' do
          get shared_users_digest_url(digest.sharing_uuid)

          expect(response).to have_http_status(:success)
          expect(response.body).to include('Year in Review')
          expect(response.body).to include('2024')
        end

        it 'includes required content in response' do
          get shared_users_digest_url(digest.sharing_uuid)

          expect(response.body).to include('2024')
          expect(response.body).to include('Distance traveled')
          expect(response.body).to include('Countries visited')
        end

        it 'uses German month abbreviations in the shared yearly chart' do
          get shared_users_digest_url(digest.sharing_uuid), params: { locale: 'de' }

          %w[Mär Mai Okt Dez].each { |month| expect(response.body).to include(month) }
        end
      end

      context 'with invalid sharing UUID' do
        it 'redirects to root with alert' do
          get shared_users_digest_url('invalid-uuid')

          expect(response).to redirect_to(root_path)
          expect(flash[:alert]).to eq('Shared digest not found or no longer available')
        end
      end

      context 'with expired sharing' do
        let(:digest) { create(:users_digest, :with_sharing_expired, user:, year: 2024) }

        it 'redirects to root with alert' do
          get shared_users_digest_url(digest.sharing_uuid)

          expect(response).to redirect_to(root_path)
          expect(flash[:alert]).to eq('Shared digest not found or no longer available')
        end
      end

      context 'with disabled sharing' do
        let(:digest) { create(:users_digest, :with_sharing_disabled, user:, year: 2024) }

        it 'redirects to root with alert' do
          get shared_users_digest_url(digest.sharing_uuid)

          expect(response).to redirect_to(root_path)
          expect(flash[:alert]).to eq('Shared digest not found or no longer available')
        end
      end
    end

    describe 'PATCH /digests/:year/sharing' do
      context 'when user is signed in' do
        let!(:digest_to_share) { create(:users_digest, user:, year: 2024) }

        before { sign_in user }

        context 'enabling sharing via JSON' do
          it 'enables sharing and returns success' do
            patch sharing_users_digest_path(year: 2024),
                  params: { enabled: '1' },
                  as: :json

            expect(response).to have_http_status(:success)

            json_response = JSON.parse(response.body)
            expect(json_response['success']).to be(true)
            expect(json_response['sharing_url']).to be_present
            expect(json_response['message']).to eq('Sharing enabled successfully')

            digest_to_share.reload
            expect(digest_to_share.sharing_enabled?).to be(true)
            expect(digest_to_share.sharing_uuid).to be_present
          end

          it 'sets custom expiration when provided' do
            patch sharing_users_digest_path(year: 2024),
                  params: { enabled: '1', expiration: '12h' },
                  as: :json

            expect(response).to have_http_status(:success)
            digest_to_share.reload
            expect(digest_to_share.sharing_enabled?).to be(true)
          end
        end

        context 'enabling sharing via Turbo Stream' do
          it 'enables sharing and returns turbo stream with sharing link' do
            patch sharing_users_digest_path(year: 2024),
                  params: { enabled: '1' },
                  headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

            expect(response).to have_http_status(:success)
            expect(response.media_type).to eq('text/vnd.turbo-stream.html')
            expect(response.body).to include('sharing-link-display')
            expect(response.body).to include('shared/digest/')

            digest_to_share.reload
            expect(digest_to_share.sharing_enabled?).to be(true)
            expect(digest_to_share.sharing_uuid).to be_present
          end
        end

        context 'disabling sharing via JSON' do
          let!(:enabled_digest) { create(:users_digest, :with_sharing_enabled, user:, year: 2023) }

          it 'disables sharing and returns success' do
            patch sharing_users_digest_path(year: 2023),
                  params: { enabled: '0' },
                  as: :json

            expect(response).to have_http_status(:success)

            json_response = JSON.parse(response.body)
            expect(json_response['success']).to be(true)
            expect(json_response['message']).to eq('Sharing disabled successfully')

            enabled_digest.reload
            expect(enabled_digest.sharing_enabled?).to be(false)
          end
        end

        context 'disabling sharing via Turbo Stream' do
          let!(:enabled_digest) { create(:users_digest, :with_sharing_enabled, user:, year: 2023) }

          it 'disables sharing and returns turbo stream' do
            patch sharing_users_digest_path(year: 2023),
                  params: { enabled: '0' },
                  headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

            expect(response).to have_http_status(:success)
            expect(response.media_type).to eq('text/vnd.turbo-stream.html')
            expect(response.body).to include('sharing-link-display')

            enabled_digest.reload
            expect(enabled_digest.sharing_enabled?).to be(false)
          end
        end

        context 'from the Wrapped panel' do
          let!(:wrapped_digest) { create(:users_digest, user:, year: 2025) }

          it 'defaults to a never-expiring link and stores the visibility toggles' do
            patch sharing_users_digest_path(year: 2025),
                  params: { enabled: '1', source: 'wrapped', visibility: { city_names: '1' } },
                  as: :json

            expect(response).to have_http_status(:success), response.body
            wrapped_digest.reload
            expect(wrapped_digest.sharing_settings['expiration']).to eq('never')
            expect(wrapped_digest.public_accessible?).to be(true)
            expect(wrapped_digest.wrapped_visible?('city_names')).to be(true)
          end

          it 'turns a default-on toggle off' do
            patch sharing_users_digest_path(year: 2025),
                  params: { enabled: '1', source: 'wrapped', visibility: { map: '0' } },
                  as: :json

            expect(wrapped_digest.reload.wrapped_visible?('map')).to be(false)
          end

          it 'keeps the stored toggles when no visibility is sent' do
            wrapped_digest.update_wrapped_visibility!('city_names' => true)

            patch sharing_users_digest_path(year: 2025),
                  params: { enabled: '1', source: 'wrapped' },
                  as: :json

            expect(wrapped_digest.reload.wrapped_visible?('city_names')).to be(true)
          end

          it 'streams the Wrapped link and scene actions instead of the modal link' do
            patch sharing_users_digest_path(year: 2025),
                  params: { enabled: '1', source: 'wrapped', visibility: { distance: '0' } },
                  headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

            expect(response.media_type).to eq('text/vnd.turbo-stream.html')
            expect(response.body).to include('wrapped-share-link')
            expect(response.body).to include('wrapped-actions-summary')
            expect(response.body).not_to include('sharing-link-display')
            expect(response.body).not_to include(users_digest_wrapped_image_path(2025, :distance))
            expect(response.body).to include(users_digest_wrapped_image_path(2025, :summary))
          end

          it 'keeps the expiration of an already shared link when a toggle changes' do
            shared = create(:users_digest, :with_sharing_enabled, user:, year: 2022)
            expires_at = shared.sharing_settings['expires_at']

            patch sharing_users_digest_path(year: 2022),
                  params: { enabled: '1', source: 'wrapped', visibility: { city_names: '1' } },
                  as: :json

            shared.reload
            expect(shared.sharing_settings['expiration']).to eq('24h')
            expect(shared.sharing_settings['expires_at']).to eq(expires_at)
            expect(shared.wrapped_visible?('city_names')).to be(true)
          end

          it 'keeps the 24h default for requests not coming from the panel' do
            patch sharing_users_digest_path(year: 2025), params: { enabled: '1' }, as: :json

            expect(wrapped_digest.reload.sharing_settings['expiration']).to eq('24h')
          end
        end

        context 'when digest does not exist' do
          it 'returns not found' do
            patch sharing_users_digest_path(year: 2020),
                  params: { enabled: '1' },
                  as: :json

            expect(response).to have_http_status(:not_found)
          end
        end
      end

      context 'when user is not signed in' do
        it 'returns unauthorized' do
          patch sharing_users_digest_path(year: 2024),
                params: { enabled: '1' },
                as: :json

          expect(response).to have_http_status(:unauthorized)
        end
      end
    end
  end
end
