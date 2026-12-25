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

        it 'hides city names by default and shows the CTA on cloud' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)

          get shared_users_digest_path(digest.sharing_uuid)

          expect(page_text).not_to include('Berlin')
          expect(response.body).not_to include('Madrid')
          expect(response.body).not_to include('Barcelona')
          expect(response.body).to include('utm_campaign=wrapped_2026')
          expect(response.body).to include('name="robots" content="noindex"')
          expect(response.body).to include(shared_users_digest_og_url(digest.sharing_uuid))
        end

        context 'with dated stamps and achievements' do
          before do
            digest.update!(travel_patterns: { 'first_entry_dates' => { 'Germany' => '2025-04-02' } })
            digest.update_wrapped_visibility!('map' => '1', 'time_by_country' => '1', 'city_names' => '1')
            progress = Achievements::Progress.exploration_for(user)
            progress.update!(state: { 'earned' => { 'JP' => '2025-05-01T18:00:00Z' } })
          end

          it 'keeps both private even when the owner shares cities and time by country' do
            get shared_users_digest_path(digest.sharing_uuid)

            expect(response.body).to include('Berlin')
            expect(response.body).not_to match(/2025-04-02|02\.04\.2025|pp-prize|Japan/)
          end

          it 'can publish dated stamps alone' do
            digest.update_wrapped_visibility!('dates' => '1')
            get shared_users_digest_path(digest.sharing_uuid)

            expect(Nokogiri::HTML(response.body).at('.pp-stamp time')&.text).to eq('02.04.2025')
            expect(response.body).not_to match(/pp-prize|Japan/)
          end

          it 'removes dates and then the whole spread from the same link when switched off' do
            link = shared_users_digest_path(digest.sharing_uuid)
            digest.update_wrapped_visibility!('dates' => '1', 'achievements' => '1')
            get link

            expect(response.headers['Cache-Control']).to include('no-store')
            page = Nokogiri::HTML(response.body)
            expect(page.at('.pp-stamp time')&.[]('datetime')).to eq('2025-04-02')
            expect(page.at('link[href*="achievements_spectral"]')).to be_present
            expect(page.at('.pp-prize [data-achievement-card-key-value="country_jp"]')).to be_present
            expect(page.at('.pp-prize [data-share-key]')).to be_nil
            expect(page.at('.pp-prize time')&.[]('datetime')).to eq('2025-05-01')

            digest.update_wrapped_visibility!('dates' => '0')
            get link
            expect(response.body).to include('pp-prize', 'Japan')
            expect(response.body).not_to match(/2025-04-02|02\.04\.2025|2025-05-01|01\.05\.2025/)

            digest.update_wrapped_visibility!('achievements' => '0')
            get link
            expect(response.body).not_to match(/pp-prize|Japan/)
          end

          it 'hides geography and silhouettes on a mapless link' do
            digest.update_wrapped_visibility!('map' => '0', 'achievements' => '1', 'dates' => '1')
            expect(Achievements::RegionSilhouettes).not_to receive(:new)
            get shared_users_digest_path(digest.sharing_uuid)

            expect(response.body).to include('pp-prize', '01.05.2025')
            expect(response.body).not_to match(/Japan|country_jp|pp-stamp__country|2025-04-02/)
          end
        end

        it 'links the CTA to the Wrapped landing page on cloud' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)

          get shared_users_digest_path(digest.sharing_uuid)

          cta = 'https://dawarich.app/wrapped?utm_source=wrapped&amp;utm_medium=shared_page&amp;utm_campaign=wrapped_2026'
          link = Nokogiri::HTML(response.body).at('a[data-testid="wrapped-cta"]')
          expect(link['href']).to eq('https://dawarich.app/wrapped?utm_source=wrapped&utm_medium=shared_page&utm_campaign=wrapped_2026')
          expect(response.body).to include(%(href="#{cta}"))
          expect(link.text).to eq(I18n.t('wrapped.public.cta_button'))
        end

        it 'links the CTA to the self-hosted instance' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

          get shared_users_digest_path(digest.sharing_uuid)

          expect(response).to have_http_status(:ok)
          link = Nokogiri::HTML(response.body).at('a[data-testid="wrapped-cta"]')
          expect(link).to be_present
          expect(link['href']).to eq(root_url)
          expect(link.text).to eq(I18n.t('wrapped.public.cta_button_self_hosted'))
          expect(link['href']).not_to include('dawarich.app')
          expect(link['href']).not_to include('2026')
          expect(response.body).not_to include('dawarich.app/wrapped')
          expect(response.body).not_to include('wrapped_2026')

          get link['href']
          expect(response).to be_redirect
          follow_redirect!
          expect(response).to have_http_status(:ok)
        end

        it 'adds Open Graph and Twitter card tags' do
          get shared_users_digest_path(digest.sharing_uuid)

          expect(response.body).to include('property="og:title"')
          expect(response.body).to include('property="og:description"')
          expect(response.body).to include('property="og:type"')
          expect(response.body).to include('name="twitter:card" content="summary_large_image"')
        end

        it 'shows only permitted statistics when the digest lacks countries for a passport' do
          digest.update!(distance: 123_000, toponyms: [], travel_patterns: {})

          get shared_users_digest_path(digest.sharing_uuid)
          expect(page_text).to include('123 km')
          expect(response.body).not_to include('og:image')

          digest.update_wrapped_visibility!('distance' => '0')
          get shared_users_digest_path(digest.sharing_uuid)
          expect(response.body).not_to include('123 km')
        end

        it 'does not advertise card images when there is not enough data for a Wrapped' do
          digest.update!(distance: 0)

          get shared_users_digest_path(digest.sharing_uuid)

          expect(response).to have_http_status(:ok)
          expect(response.body).not_to include(shared_users_digest_og_url(digest.sharing_uuid))
          expect(response.body).not_to include(shared_users_digest_story_path(digest.sharing_uuid))
        end

        it 'links the CTA to the self-hosted instance when there is not enough data' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
          digest.update!(distance: 0)

          get shared_users_digest_path(digest.sharing_uuid)

          expect(response).to have_http_status(:ok)
          link = Nokogiri::HTML(response.body).at('a[data-testid="wrapped-cta"]')
          expect(link).to be_present
          expect(link['href']).to eq(root_url)
          expect(link.text).to eq(I18n.t('wrapped.public.cta_button_self_hosted'))
          expect(response.body).not_to include('dawarich.app/wrapped')
          expect(response.body).not_to include('wrapped_2026')

          get link['href']
          expect(response).to be_redirect
          follow_redirect!
          expect(response).to have_http_status(:ok)
        end

        it 'renders a numeric fallback for a legacy digest with country names stored as an object' do
          digest.update!(toponyms: { 'Germany' => [] }, travel_patterns: {})

          get shared_users_digest_path(digest.sharing_uuid)

          expect(response).to have_http_status(:ok)
          expect(page_text).to include('500 km')
          expect(response.body).not_to include('og:image')
        end

        it 'describes the missing map without claiming visible cities are private' do
          digest.update_wrapped_visibility!('city_names' => '1', 'map' => '0')

          get shared_users_digest_path(digest.sharing_uuid)

          page = Nokogiri::HTML(response.body)
          expect(page.css('#pp-map > .pp-page').size).to eq(2)
          expect(page.at_css('#pp-map .pp-city-list').text).to include('Berlin')
          expect(page.css('#pp-map .pp-map, #pp-map .pp-compass, #pp-map pattern')).to be_empty
          expect(page.css('.pp-page__number .sr-only')[1].text).to eq(I18n.t('wrapped.passport.page', number: 2))
          expect(page_text).to include('Berlin', 'No map is shown in this travel passport.')
          expect(page_text).not_to include('Germany')
        end

        it 'never highlights a first visit outside the stored Lite window on the public map' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
          user.update!(plan: :lite)
          create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA')
          create(:country, name: 'Germany', iso_a2: 'DE', iso_a3: 'DEU')
          allow(Users::Digests::Wrapped::WorldMap).to receive(:paths)
            .and_return('FR' => 'M0 0L1 1Z', 'DE' => 'M2 2L3 3Z')
          digest.update!(toponyms: [{ 'country' => 'Germany', 'cities' => [] }],
                         travel_patterns: { 'visited_country_codes' => ['DE'] },
                         first_time_visits: { 'countries' => %w[France Germany] })
          digest.update_wrapped_visibility!('map' => '1')

          get shared_users_digest_path(digest.sharing_uuid)

          map = Nokogiri::HTML(response.body)
          expect(map.css('.pp-land--new').map { |path| path['data-code'] }).to eq(['DE'])
          expect(map.at_css('.pp-field--new dd').text).to eq('1')
        end

        it 'does not publish unscoped transport or comparisons from a legacy Lite digest' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
          user.update!(plan: :lite)
          travel_to(Time.utc(2026, 9, 6, 12)) do
            digest.update!(travel_patterns: { 'activity_breakdown' => { 'driving' => { 'percentage' => 100 } } })
            digest.update_wrapped_visibility!('transport' => '1', 'year_over_year' => '1')
            get shared_users_digest_path(digest.sharing_uuid)

            expect(page_text).not_to include('Driving', '+15%')
          end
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
          expect(page_text).not_to include(I18n.t('wrapped.passport.days', count: 7))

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

        it 'keeps the monthly bars but hides their distances when distance is private' do
          digest.update!(monthly_distances: { '1' => '150000', '12' => '1800000' })
          digest.update_wrapped_visibility!('monthly' => '1', 'distance' => '0')

          get shared_users_digest_path(digest.sharing_uuid)

          expect(Nokogiri::HTML(response.body).css('.pp-month__bar').size).to eq(2)
          expect(response.body).not_to include('150 km', '1,800 km')

          digest.update_wrapped_visibility!('distance' => '1')
          get shared_users_digest_path(digest.sharing_uuid)
          expect(page_text).to include('150 km', '1,800 km')
        end

        it 'shows the monthly log only when the owner turned it on' do
          get shared_users_digest_path(digest.sharing_uuid)
          expect(response.body).not_to include('pp-months')

          digest.update_wrapped_visibility!('monthly' => '1')
          get shared_users_digest_path(digest.sharing_uuid)
          expect(response.body).to include('pp-months')
        end

        it 'keeps a legacy Lite link numeric until the owner opts in to sharing countries' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
          user.update!(plan: :lite)
          legacy = create(:users_digest, user:, year: 2022, sharing_settings: {
                            'enabled' => true, 'expiration' => '24h', 'expires_at' => 1.day.from_now.iso8601
                          })
          legacy.update!(monthly_distances: { '1' => '150000', '12' => '1800000' })
          user.update!(plan: :pro)

          get shared_users_digest_path(legacy.sharing_uuid)
          expect(page_text).to include('Distance traveled')
          expect(page_text).not_to include('Germany')
          expect(page_text).not_to include('December')
          expect(legacy.wrapped_visibility).to include('map' => false, 'transport' => false, 'year_over_year' => false)

          legacy.update_wrapped_visibility!('map' => '1')
          get shared_users_digest_path(legacy.sharing_uuid)
          expect(page_text).to include('Germany')
          expect(page_text).not_to include('December')

          legacy.update_wrapped_visibility!('monthly' => '1')
          get shared_users_digest_path(legacy.sharing_uuid)
          expect(page_text).to include('December')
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

        it 'keeps the original Lite visibility on the same permanent link after a plan upgrade' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
          user.update!(plan: :lite)
          published = create(:users_digest, user:, year: 2021)
          published.enable_sharing!(expiration: 'never')
          uuid = published.sharing_uuid
          user.update!(plan: :pro)

          get shared_users_digest_path(uuid)
          expect(response).to have_http_status(:ok)
          expect(page_text).not_to include('Germany')
          get shared_users_digest_og_path(uuid)
          expect(response).to have_http_status(:ok)
          expect(SvgRasterizer).to have_received(:call) do |svg, **_options|
            expect(svg).not_to include('GERMANY')
          end
          expect(published.reload.wrapped_visibility).to include('map' => false, 'transport' => false,
                                                                 'year_over_year' => false)
        end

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

        context 'after a Cloud subscription expires' do
          before do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
            digest_to_share.enable_sharing!(expiration: 'never')
            user.update!(active_until: 1.day.ago)
          end

          it 'allows revoking a permanent link and both public images from Wrapped' do
            uuid = digest_to_share.sharing_uuid
            get users_digest_wrapped_path(2024)
            expect(response.body).to include('id="wrapped_enabled"')

            patch sharing_users_digest_path(year: 2024),
                  params: { enabled: '0', source: 'wrapped', sharing_version: digest_to_share.sharing_version },
                  as: :turbo_stream
            expect(response).to have_http_status(:ok)
            get shared_users_digest_path(uuid)
            expect(response).to redirect_to(root_path)
            get shared_users_digest_og_path(uuid)
            expect(response).to have_http_status(:not_found)
            get shared_users_digest_story_path(uuid)
            expect(response).to have_http_status(:not_found)
          end

          it 'allows revocation from the modal but still blocks visibility edits and publishing' do
            patch sharing_users_digest_path(year: 2024), params: { expiration: '24h' }, as: :turbo_stream
            expect(digest_to_share.reload.sharing_enabled?).to be(false)

            patch sharing_users_digest_path(year: 2024), params: { enabled: '0', visibility: { city_names: '1' } }
            expect(response).to redirect_to(root_path)
            expect(digest_to_share.reload.wrapped_visible?(:city_names)).to be(false)

            patch sharing_users_digest_path(year: 2024), params: { enabled: '1' }
            expect(response).to redirect_to(root_path)
            expect(digest_to_share.reload.sharing_enabled?).to be(false)
          end
        end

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

          it 'saves the two passport choices independently through the sharing form' do
            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', enabled: '1', visibility: { dates: '1', achievements: '1' } },
                  as: :turbo_stream
            expect(response).to have_http_status(:ok)
            expect(wrapped_digest.reload.wrapped_visibility).to include('dates' => true, 'achievements' => true)
            version = response.headers['X-Digest-Sharing-Version']

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', sharing_version: version, visibility: { dates: '0' } },
                  as: :turbo_stream
            expect(response).to have_http_status(:ok)
            expect(wrapped_digest.reload.wrapped_visibility).to include('dates' => false, 'achievements' => true)
          end

          it 'rejects a stale Wrapped edit after another tab publishes through the digest dialog' do
            get users_digest_wrapped_path(2025)
            version = Nokogiri::HTML(response.body).at('input[name="sharing_version"]')&.[]('value')
            get users_digest_path(year: 2025)
            dialog = Nokogiri::HTML(response.body).at('#sharing_modal input[name="sharing_version"]')
            expect(dialog&.[]('value')).to be_present
            expect(dialog['value']).to eq(version)

            patch sharing_users_digest_path(year: 2025),
                  params: { enabled: '1', expiration: '24h', sharing_version: version }, as: :turbo_stream
            expect(response).to have_http_status(:ok)
            current = response.headers['X-Digest-Sharing-Version']
            expect(current).to be_present
            expect(current).not_to eq(version)

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', visibility: { city_names: '1' }, sharing_version: version },
                  as: :turbo_stream
            expect(response).to have_http_status(:conflict)
            expect(wrapped_digest.reload.wrapped_visible?(:city_names)).to be(false)
            get shared_users_digest_path(wrapped_digest.sharing_uuid)
            expect(Nokogiri::HTML(response.body).at('[data-testid="wrapped-public"]').text).not_to include('Berlin')

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', visibility: { city_names: '1' }, sharing_version: current },
                  as: :turbo_stream
            expect(response).to have_http_status(:ok)
            expect(wrapped_digest.reload.wrapped_visible?(:city_names)).to be(true)
          end

          it 'does not let a stale digest dialog republish a revoked Wrapped link' do
            wrapped_digest.enable_sharing!(expiration: 'never')
            get users_digest_path(year: 2025)
            version = Nokogiri::HTML(response.body).at('#sharing_modal input[name="sharing_version"]')&.[]('value')
            wrapped_digest.disable_sharing!

            patch sharing_users_digest_path(year: 2025),
                  params: { enabled: '1', expiration: '24h', sharing_version: version }, as: :turbo_stream
            expect(response).to have_http_status(:conflict)
            expect(wrapped_digest.reload.sharing_enabled?).to be(false)
          end

          it 'keeps the restricted switches when a Pro user disables and republishes a pre-Wrapped link' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
            user.update!(plan: :pro)
            wrapped_digest.update!(sharing_settings: { 'enabled' => true, 'expiration' => '24h',
                                                       'expires_at' => 1.day.from_now.iso8601 })
            allow(SvgRasterizer).to receive(:call) { |svg, **_options| svg }
            previous_uuid = wrapped_digest.sharing_uuid
            visibility = wrapped_digest.wrapped_visibility
            expect(visibility).to include('map' => false, 'transport' => false, 'year_over_year' => false)

            %w[0 1].each do |enabled|
              patch sharing_users_digest_path(year: 2025), params: { source: 'wrapped', enabled: }, as: :turbo_stream

              expect(response).to have_http_status(:ok)
              expect(wrapped_digest.reload.sharing_enabled?).to eq(enabled == '1')
              expect(wrapped_digest.wrapped_visibility).to eq(visibility)
              get users_digest_wrapped_image_path(2025, :summary)
              expect(response).to have_http_status(:ok)
              expect(response.body).not_to include('GERMANY')
            end

            expect(wrapped_digest.sharing_uuid).not_to eq(previous_uuid)
            get shared_users_digest_path(wrapped_digest.sharing_uuid)
            expect(page_text).not_to include('Germany')
            get shared_users_digest_og_path(wrapped_digest.sharing_uuid)
            expect(response).to have_http_status(:ok)
            expect(response.body).not_to include('GERMANY')
          end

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

            it 'does not restore access when a stale tab requests a new link after revocation' do
              wrapped_digest.enable_sharing!(expiration: 'never')
              wrapped_digest.disable_sharing!

              patch sharing_users_digest_path(year: 2025),
                    params: { enabled: '1', source: 'wrapped', regenerate: '1' }, as: :turbo_stream

              expect(wrapped_digest.reload.public_accessible?).to be(false)
            end

            it 'preserves the original expiry when rotating a timed link' do
              wrapped_digest.enable_sharing!(expiration: '1h')
              previous = wrapped_digest.sharing_settings

              patch sharing_users_digest_path(year: 2025),
                    params: { enabled: '1', source: 'wrapped', regenerate: '1' }, as: :turbo_stream

              expect(wrapped_digest.reload.sharing_settings).to eq(previous)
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

          it 'offers the new link button on self-hosted while the link is public' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
            wrapped_digest.enable_sharing!(expiration: 'never')

            get users_digest_wrapped_path(2025)

            page = Nokogiri::HTML(response.body)
            expect(page.at('[data-testid="wrapped-new-link"]')).to be_present
            expect(page.at('#wrapped_link')['value']).to eq(shared_users_digest_url(wrapped_digest.sharing_uuid))
          end

          it 'shows the public link switch on self-hosted and keeps the visibility switches' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

            get users_digest_wrapped_path(2025)

            panel = Nokogiri::HTML(response.body).at('[data-testid="wrapped-share-panel"]')
            expect(panel.at('input[name="enabled"]')).to be_present
            expect(panel.at('input[name="visibility[map]"]')).to be_present
          end

          it 'refreshes the public access warning when the owner enables and revokes a link' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
            target = 'turbo-stream[action="update"][target="wrapped-sharing-notice"] template'

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', enabled: '1' }, as: :turbo_stream

            notice = Nokogiri::HTML.fragment(response.body).at_css(target)
            expect(notice).to be_present
            expect(notice.text).to include(I18n.t('wrapped.panel.active_digest'))
            expect(notice.at_css('a')['href']).to eq(users_digest_path(year: 2025))

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', enabled: '0' }, as: :turbo_stream

            notice = Nokogiri::HTML.fragment(response.body).at_css(target)
            expect(notice).to be_present
            expect(notice.inner_html.strip).to be_empty
          end

          it 'enables and disables the instance link through self-hosted Wrapped saves' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', enabled: '1' }, as: :turbo_stream

            expect(response).to have_http_status(:ok)
            digest = wrapped_digest.reload
            expect(digest.public_accessible?).to be(true)
            url = shared_users_digest_url(digest.sharing_uuid)
            expect(response.body).to include(url)
            expect(response.body).not_to include('dawarich.app')
            expect(response.body).not_to include('wrapped_2026')

            get url
            expect(response).to have_http_status(:ok)
            expect(response.body).to include('data-testid="wrapped-public"')

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', enabled: '0' }, as: :turbo_stream

            expect(response).to have_http_status(:ok)
            expect(wrapped_digest.reload.public_accessible?).to be(false)
            expect(response.body).to include(I18n.t('wrapped.panel.link_disabled'))
            expect(response.body).not_to include('/shared/digest/')
          end

          it 'keeps a disabled self-hosted link private when only visibility changes' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', visibility: { city_names: '1' } }, as: :turbo_stream

            expect(response).to have_http_status(:ok)
            expect(wrapped_digest.reload.public_accessible?).to be(false)
            expect(response.body).to include(I18n.t('wrapped.panel.link_disabled'))
          end

          it 'rotates the self-hosted link and keeps the new instance URL public' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
            wrapped_digest.enable_sharing!(expiration: 'never')
            previous_uuid = wrapped_digest.sharing_uuid

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', enabled: '1', regenerate: '1' }, as: :turbo_stream

            expect(response).to have_http_status(:ok)
            digest = wrapped_digest.reload
            expect(digest.sharing_uuid).not_to eq(previous_uuid)
            expect(response.body).to include(shared_users_digest_url(digest.sharing_uuid))
            expect(response.body).not_to include('dawarich.app')
            expect(response.body).not_to include('wrapped_2026')

            get shared_users_digest_path(previous_uuid)
            expect(response).to redirect_to(root_path)
            get shared_users_digest_path(digest.sharing_uuid)
            expect(response).to have_http_status(:ok)
          end

          it 'builds the self-hosted sticker link on the request host' do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
            wrapped_digest.enable_sharing!(expiration: 'never')
            host! 'dawarich.example.test'

            get users_digest_wrapped_path(2025)

            link = URI.parse(Nokogiri::HTML(response.body).at('#wrapped_link')['value'])
            expect(link.host).to eq('dawarich.example.test')
            expect(link.path).to eq("/shared/digest/#{wrapped_digest.sharing_uuid}")
            expect(link.query).to be_nil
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

          it 'reports a failed visibility save to Turbo so stale cards stay unavailable' do
            allow(ExceptionReporter).to receive(:call)
            allow_any_instance_of(Users::Digest).to receive(:update_wrapped_visibility!).and_raise(StandardError)

            patch sharing_users_digest_path(year: 2025),
                  params: { source: 'wrapped', visibility: { map: '0' } }, as: :turbo_stream

            expect(response).to have_http_status(:unprocessable_content)
            expect(response.media_type).to eq('text/vnd.turbo-stream.html')
          end

          it 'reports an unexpected failure before answering with an error' do
            allow(ExceptionReporter).to receive(:call)
            allow_any_instance_of(Users::Digest).to receive(:enable_sharing!).and_raise(StandardError, 'boom')

            patch sharing_users_digest_path(year: 2025),
                  params: { enabled: '1', source: 'wrapped', visibility: { city_names: '1' } },
                  as: :json

            expect(wrapped_digest.reload.wrapped_visible?(:city_names)).to be(false)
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
