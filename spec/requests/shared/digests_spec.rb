# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Shared::Digests', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  def page_text
    document = Nokogiri::HTML(response.body)
    document.css('script').remove
    document.at('body').text
  end

  context 'public sharing' do
    let(:user) { create(:user) }
    let(:digest) { create(:users_digest, :with_sharing_enabled, user:, year: 2024) }

    describe 'GET /shared/digest/:uuid' do
      context 'with valid sharing UUID' do
        it 'renders the public Wrapped page' do
          get shared_users_digest_url(digest.sharing_uuid)

          expect(response).to have_http_status(:success)
          expect(response.body).to include('2024')
          expect(response.body).to include('Distance traveled')
          expect(response.body).to include('data-controller="passport"')
        end

        it 'renders in the owner locale with German month abbreviations in the chart' do
          user.update!(settings: user.settings.merge('locale' => 'de'))
          digest.update_wrapped_visibility!('monthly' => '1')

          get shared_users_digest_url(digest.sharing_uuid), params: { locale: 'en' }

          %w[Mär Mai Okt Dez].each { |month| expect(response.body).to include(month) }
        end
      end

      context 'public Wrapped page' do
        let(:digest) { create(:users_digest, user:, year: 2025).tap { _1.enable_sharing!(expiration: 'never') } }

        it 'hides city names by default and shows the CTA' do
          get shared_users_digest_path(digest.sharing_uuid)

          expect(page_text).not_to include('Berlin')
          expect(response.body).not_to include('Madrid')
          expect(response.body).not_to include('Barcelona')
          expect(response.body).to include('utm_campaign=wrapped_2026')
          expect(response.body).to include('name="robots" content="noindex"')
          expect(response.body).to include(shared_users_digest_og_url(digest.sharing_uuid))
        end

        it 'links the CTA to the Wrapped landing page' do
          get shared_users_digest_path(digest.sharing_uuid)

          cta = 'https://dawarich.app/wrapped?utm_source=wrapped&amp;utm_medium=shared_page&amp;utm_campaign=wrapped_2026'
          expect(response.body).to include(%(href="#{cta}"))
        end

        it 'adds Open Graph and Twitter card tags' do
          get shared_users_digest_path(digest.sharing_uuid)

          expect(response.body).to include('property="og:title"')
          expect(response.body).to include('property="og:description"')
          expect(response.body).to include('property="og:type"')
          expect(response.body).to include('name="twitter:card" content="summary_large_image"')
        end

        it 'does not advertise card images when there is not enough data for a Wrapped' do
          digest.update!(distance: 0)

          get shared_users_digest_path(digest.sharing_uuid)

          expect(response).to have_http_status(:ok)
          expect(response.body).not_to include(shared_users_digest_og_url(digest.sharing_uuid))
          expect(response.body).not_to include(shared_users_digest_story_path(digest.sharing_uuid))
        end

        it 'lists city names when the owner turned them on' do
          digest.update_wrapped_visibility!('city_names' => '1')

          get shared_users_digest_path(digest.sharing_uuid)

          expect(page_text).to include('Berlin')
          expect(response.body).to include('Madrid')
          expect(response.body).to include('Barcelona')
        end

        it 'shows time per country only when the owner turned it on' do
          get shared_users_digest_path(digest.sharing_uuid)
          expect(response.body).not_to include('pp-stamp__days')

          digest.update_wrapped_visibility!('time_by_country' => '1')
          get shared_users_digest_path(digest.sharing_uuid)
          expect(response.body).to include(I18n.t('wrapped.passport.days', count: 7))
        end

        it 'keeps the busiest month distance private while the monthly log is off' do
          digest.update!(monthly_distances: { '1' => '150000', '12' => '1800000' })

          get shared_users_digest_path(digest.sharing_uuid)

          expect(page_text).to include('December')
          expect(page_text).not_to include('1,800 km')
        end

        it 'shows the monthly log only when the owner turned it on' do
          get shared_users_digest_path(digest.sharing_uuid)
          expect(response.body).not_to include('pp-months')

          digest.update_wrapped_visibility!('monthly' => '1')
          get shared_users_digest_path(digest.sharing_uuid)
          expect(response.body).to include('pp-months')
        end

        it 'shows the content regardless of the owner plan' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
          user.update!(plan: :lite)
          digest.update_wrapped_visibility!('city_names' => '1')

          get shared_users_digest_path(digest.sharing_uuid)

          expect(page_text).to include('Berlin')
        end
      end

      describe 'public PNGs' do
        let(:digest) { create(:users_digest, user:, year: 2025).tap { _1.enable_sharing!(expiration: 'never') } }

        before { allow(SvgRasterizer).to receive(:call).and_return('PNG') }

        it 'serves the OG card without caching headers that leak to proxies' do
          get shared_users_digest_og_path(digest.sharing_uuid)

          expect(response).to have_http_status(:ok)
          expect(response.media_type).to eq('image/png')
          expect(response.headers['Cache-Control']).to include('no-store')
          expect(SvgRasterizer).to have_received(:call).with(anything, width: 1200, height: 630)
        end

        it 'serves the story card' do
          get shared_users_digest_story_path(digest.sharing_uuid)

          expect(response).to have_http_status(:ok)
          expect(SvgRasterizer).to have_received(:call).with(anything, width: 1080, height: 1920)
        end

        it 'returns 404 for the PNG once sharing is disabled' do
          digest.disable_sharing!

          get shared_users_digest_og_path(digest.sharing_uuid)

          expect(response).to have_http_status(:not_found)
          expect(response.body).to be_empty
        end

        it 'stops serving a cached card once sharing is disabled' do
          get shared_users_digest_og_path(digest.sharing_uuid)
          expect(response).to have_http_status(:ok)

          digest.disable_sharing!
          get shared_users_digest_og_path(digest.sharing_uuid)

          expect(response).to have_http_status(:not_found)
          expect(response.body).to be_empty
        end

        it 'stops serving a cached card once the link expires' do
          expiring = create(:users_digest, :with_sharing_enabled, user:, year: 2023)
          get shared_users_digest_story_path(expiring.sharing_uuid)
          expect(response).to have_http_status(:ok)

          travel_to(Time.zone.parse(expiring.sharing_settings['expires_at']) + 1.minute) do
            get shared_users_digest_story_path(expiring.sharing_uuid)
          end

          expect(response).to have_http_status(:not_found)
          expect(response.body).to be_empty
        end

        it 'returns 404 for an unknown link' do
          get shared_users_digest_story_path(SecureRandom.uuid)

          expect(response).to have_http_status(:not_found)
        end

        it 'returns 404 once the link has expired' do
          expired = create(:users_digest, :with_sharing_expired, user:, year: 2023)

          get shared_users_digest_og_path(expired.sharing_uuid)

          expect(response).to have_http_status(:not_found)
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

          it 'disables sharing when the unchecked modal switch sends no enabled field' do
            patch sharing_users_digest_path(year: 2023),
                  params: { expiration: '24h' },
                  headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

            expect(enabled_digest.reload.sharing_enabled?).to be(false)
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

          it 'turns an already shared time-limited link into a never-expiring one' do
            shared = create(:users_digest, :with_sharing_enabled, user:, year: 2022)
            uuid = shared.sharing_uuid

            patch sharing_users_digest_path(year: 2022),
                  params: { enabled: '1', source: 'wrapped', visibility: { city_names: '1' } },
                  as: :json

            shared.reload
            expect(shared.sharing_settings['expiration']).to eq('never')
            expect(shared.sharing_settings['expires_at']).to be_nil
            expect(shared.sharing_uuid).to eq(uuid)
            expect(shared.wrapped_visible?('city_names')).to be(true)
          end

          it 'ignores an expiration sent along with a panel save' do
            patch sharing_users_digest_path(year: 2025),
                  params: { enabled: '1', source: 'wrapped', expiration: '1h' },
                  as: :json

            expect(wrapped_digest.reload.sharing_settings['expiration']).to eq('never')
          end

          context 'when asked for a new link' do
            before do
              allow(SvgRasterizer).to receive(:call).and_return('PNG')
              allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
            end

            it 'rotates the link so the old one stops working' do
              wrapped_digest.enable_sharing!(expiration: 'never')
              old_uuid = wrapped_digest.sharing_uuid

              patch sharing_users_digest_path(year: 2025),
                    params: { enabled: '1', source: 'wrapped', regenerate: '1' },
                    headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

              new_uuid = wrapped_digest.reload.sharing_uuid
              expect(new_uuid).not_to eq(old_uuid)
              expect(wrapped_digest.public_accessible?).to be(true)
              expect(response.body).to include('wrapped-share-link')
              expect(response.body).to include(shared_users_digest_url(new_uuid))
              expect(response.body).not_to include(old_uuid)

              get shared_users_digest_path(old_uuid)
              expect(response).to redirect_to(root_path)

              get shared_users_digest_og_path(old_uuid)
              expect(response).to have_http_status(:not_found)

              get shared_users_digest_path(new_uuid)
              expect(response).to have_http_status(:ok)

              get shared_users_digest_og_path(new_uuid)
              expect(response).to have_http_status(:ok)
            end

            it 'offers the new link button only while the link is public' do
              get users_digest_wrapped_path(2025)
              expect(Nokogiri::HTML(response.body).at('[data-testid="wrapped-new-link"]')).to be_nil

              wrapped_digest.enable_sharing!(expiration: 'never')
              get users_digest_wrapped_path(2025)
              button = Nokogiri::HTML(response.body).at('[data-testid="wrapped-new-link"]')
              form = button.ancestors('form').first

              expect(form['action']).to eq(sharing_users_digest_path(year: 2025))
              expect(form.at('input[name="regenerate"]')['value']).to eq('1')
              expect(form.at('input[name="enabled"]')['value']).to eq('1')
              expect(form.at('input[name="source"]')['value']).to eq('wrapped')
            end
          end

          it 'offers no new link button on self-hosted, where the panel shows the dawarich.app link' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
            wrapped_digest.enable_sharing!(expiration: 'never')

            get users_digest_wrapped_path(2025)

            expect(Nokogiri::HTML(response.body).at('[data-testid="wrapped-new-link"]')).to be_nil
          end

          it 'hides the public link switch on self-hosted and keeps the visibility switches' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

            get users_digest_wrapped_path(2025)

            panel = Nokogiri::HTML(response.body).at('[data-testid="wrapped-share-panel"]')
            expect(panel.at('input[name="enabled"]')).to be_nil
            expect(panel.at('input[name="visibility[map]"]')).to be_present
          end

          it 'leaves the public link alone when a visibility change carries no switch' do
            wrapped_digest.enable_sharing!(expiration: '24h')

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', visibility: { city_names: '1' } },
                  as: :turbo_stream

            wrapped_digest.reload
            expect(wrapped_digest.wrapped_visible?(:city_names)).to be(true)
            expect(wrapped_digest.sharing_enabled?).to be(true)
            expect(wrapped_digest.sharing_settings['expiration']).to eq('24h')
          end

          it 'reports an unexpected failure before answering with an error' do
            allow(ExceptionReporter).to receive(:call)
            allow_any_instance_of(Users::Digest).to receive(:enable_sharing!).and_raise(StandardError, 'boom')

            patch sharing_users_digest_path(year: 2025),
                  params: { enabled: '1', source: 'wrapped' },
                  as: :json

            expect(response).to have_http_status(:unprocessable_content)
            expect(ExceptionReporter).to have_received(:call).with(an_instance_of(StandardError), anything)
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
