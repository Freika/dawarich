# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/digests', type: :request do
  context 'when user is not signed in' do
    describe 'GET /index' do
      it 'redirects to the sign in page' do
        get users_digests_url

        expect(response.status).to eq(302)
      end
    end

    describe 'GET /show' do
      it 'redirects to the sign in page' do
        get users_digest_url(year: 2024)

        expect(response).to redirect_to(new_user_session_path)
      end
    end

    describe 'POST /create' do
      it 'redirects to the sign in page' do
        post users_digests_url, params: { year: 2024 }

        expect(response.status).to eq(302)
      end
    end

    describe 'DELETE /destroy' do
      it 'redirects to the sign in page' do
        delete users_digest_url(year: 2024)

        expect(response).to redirect_to(new_user_session_path)
      end
    end
  end

  context 'when user is signed in' do
    let(:user) { create(:user) }

    before { sign_in user }

    describe 'GET /index' do
      it 'renders a successful response' do
        get users_digests_url

        expect(response.status).to eq(200)
      end

      it 'displays existing digests' do
        create(:users_digest, user:, year: 2024)

        get users_digests_url

        expect(response.body).to include('2024')
      end

      it 'shows empty state when no digests exist' do
        get users_digests_url

        expect(response.body).to include('No Year-End Digests Yet')
      end
    end

    describe 'GET /show' do
      let!(:digest) { create(:users_digest, user:, year: 2024) }

      it 'renders a successful response' do
        get users_digest_url(year: 2024)

        expect(response.status).to eq(200)
      end

      it 'lets owners revoke a legacy link after upgrading from Lite' do
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
        user.update!(plan: :lite, active_until: 1.month.from_now)
        digest.update!(toponyms: { 'Germany' => [] }, travel_patterns: {})
        patch sharing_users_digest_path(year: 2024), params: { enabled: '1', expiration: 'never' }, as: :turbo_stream
        expect(digest.reload.public_accessible?).to be(true)

        user.update!(plan: :pro)
        get users_digest_path(year: 2024)
        dialog = Nokogiri::HTML(response.body).at_css('#sharing_modal')
        version = dialog.at_css('input[name="sharing_version"]')['value']
        patch sharing_users_digest_path(year: 2024), params: { sharing_version: version }, as: :turbo_stream

        expect(digest.reload.public_accessible?).to be(false)
        get shared_users_digest_path(digest.sharing_uuid)
        expect(response).to redirect_to(root_path)
      end

      it 'includes countries known only from points in the list and details' do
        create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA')
        digest.update!(toponyms: [{ 'country' => 'Germany', 'cities' => [] }],
                       travel_patterns: { 'visited_country_codes' => %w[DE FR] })
        [users_digests_path, users_digest_path(year: 2024)].each do |url|
          get url
          expect(Nokogiri::HTML(response.body).at_css('.stat-value.text-secondary').text.strip).to eq('2')
        end
      end

      describe 'share modal expiration' do
        def selected_expiration
          Nokogiri::HTML(response.body).at('select[name="expiration"] option[selected]')&.[]('value')
        end

        it 'preselects never for a never-expiring link so re-saving keeps it' do
          digest.enable_sharing!(expiration: 'never')

          get users_digest_url(year: 2024)

          expect(selected_expiration).to eq('never')
        end

        it 'preselects 24 hours when no expiration is stored' do
          get users_digest_url(year: 2024)

          expect(selected_expiration).to eq('24h')
        end

        it 'preselects 24 hours again after sharing was turned off' do
          digest.enable_sharing!(expiration: 'never')
          digest.disable_sharing!

          get users_digest_url(year: 2024)

          expect(selected_expiration).to eq('24h')
        end

        it 'keeps a stored time limit selected' do
          digest.enable_sharing!(expiration: '1w')

          get users_digest_url(year: 2024)

          expect(selected_expiration).to eq('1w')
        end
      end

      it 'includes digest content' do
        get users_digest_url(year: 2024)

        expect(response.body).to include('2024 Year in Review')
        expect(response.body).to include('Distance Traveled')
      end

      it 'redirects when digest not found' do
        get users_digest_url(year: 2020)

        expect(response).to redirect_to(users_digests_path)
        expect(flash[:alert]).to eq('Digest not found')
      end

      context 'when user is on Pro plan' do
        before { user.update_column(:plan, User.plans[:pro]) }

        it 'shows full digest with monthly chart and detailed stats' do
          get users_digest_url(year: 2024)

          expect(response.body).to include('Your Year, Month by Month')
          expect(response.body).to include('First Time Visits')
          expect(response.body).to include('All-Time Stats')
          expect(response.body).to include('Countries & Cities')
        end

        describe 'new cities' do
          def set_new_cities(cities)
            toponyms = [{ 'country' => 'Germany', 'cities' => cities.map { |city| { 'city' => city } } }]
            digest.update!(toponyms:, first_time_visits: { 'countries' => [], 'cities' => cities })
          end

          def new_cities_section
            Nokogiri::HTML(response.body).css('h3').find { |heading| heading.text == 'New Cities' }.parent
          end

          def city_names(node)
            node.css('li').map { |item| item.text.strip }
          end

          it 'lists every new city, with those past the tenth behind an expander' do
            long_name = "Testville#{'x' * 80}"
            cities = (1..299).map { |number| format('Testville %03d', number) } << long_name
            set_new_cities(cities)

            get users_digest_url(year: 2024)

            expect(new_cities_section.text).to include(*cities)
            expect(city_names(new_cities_section)).to eq(cities)
            expander = new_cities_section.at('details')
            expect(city_names(expander)).to eq(cities.drop(10))
            expect(expander.at('summary').text.squish).to eq('+290 more')
            expect(expander['open']).to be_nil
          end

          it 'shows no expander when every new city already fits' do
            cities = (1..10).map { |number| format('Testville %03d', number) }
            set_new_cities(cities)

            get users_digest_url(year: 2024)

            expect(city_names(new_cities_section)).to eq(cities)
            expect(new_cities_section.at('details')).to be_nil
          end
        end

        it 'uses German month abbreviations in the yearly chart' do
          get users_digest_url(year: 2024), params: { locale: 'de' }

          %w[Mär Mai Okt Dez].each { |month| expect(response.body).to include(month) }
        end
      end

      context 'when user is on Lite plan' do
        before do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
          user.update_column(:plan, User.plans[:lite])
        end

        it 'shows limited digest without monthly chart' do
          get users_digest_url(year: 2024)

          expect(response.body).to include('Distance Traveled')
          expect(response.body).to include('Countries')
          expect(response.body).to include('Cities')
          expect(response.body).not_to include('Your Year, Month by Month')
        end

        it 'does not show first time visits detail' do
          get users_digest_url(year: 2024)

          expect(response.body).not_to include('First Time Visits')
        end

        it 'does not show all-time stats' do
          get users_digest_url(year: 2024)

          expect(response.body).not_to include('All-Time Stats')
        end

        it 'does not show detailed countries and cities list' do
          get users_digest_url(year: 2024)

          expect(response.body).not_to include('Countries & Cities')
        end

        it 'shows an upgrade prompt' do
          get users_digest_url(year: 2024)

          expect(response.body).to include('Upgrade to Pro')
          expect(response.body).to include('full year-in-review')
        end
      end

      context 'when self-hosted (bypasses plan gates)' do
        before do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
          user.update_column(:plan, User.plans[:lite])
        end

        it 'shows full digest regardless of plan' do
          get users_digest_url(year: 2024)

          expect(response.body).to include('Your Year, Month by Month')
          expect(response.body).to include('All-Time Stats')
        end
      end
    end

    describe 'POST /create' do
      context 'with valid year' do
        before do
          create(:stat, user:, year: 2024, month: 1)
        end

        it 'enqueues Users::Digests::Yearly::CalculatingJob' do
          post users_digests_url, params: { year: 2024 }

          expect(Users::Digests::Yearly::CalculatingJob).to have_been_enqueued.with(user.id, 2024)
        end

        it 'redirects with success notice' do
          post users_digests_url, params: { year: 2024 }

          expect(response).to redirect_to(users_digests_path)
          expect(flash[:notice]).to include('is being generated')
        end
      end

      context 'with invalid year' do
        it 'redirects with alert for year with no stats' do
          post users_digests_url, params: { year: 2024 }

          expect(response).to redirect_to(users_digests_path)
          expect(flash[:alert]).to eq('Invalid year selected')
        end

        it 'redirects with alert for year before 1970' do
          post users_digests_url, params: { year: 1969 }

          expect(response).to redirect_to(users_digests_path)
          expect(flash[:alert]).to eq('Invalid year selected')
        end

        it 'redirects with alert for future year' do
          post users_digests_url, params: { year: Time.current.year + 1 }

          expect(response).to redirect_to(users_digests_path)
          expect(flash[:alert]).to eq('Invalid year selected')
        end
      end

      context 'when user is inactive' do
        before do
          create(:stat, user:, year: 2024, month: 1)
          user.update(status: :inactive, active_until: 1.day.ago)
        end

        it 'returns an unauthorized response' do
          post users_digests_url, params: { year: 2024 }

          expect(response).to redirect_to(root_path)
          expect(flash[:notice]).to eq('Your account is not active.')
        end
      end
    end

    describe 'Wrapped entry points' do
      include ActiveSupport::Testing::TimeHelpers

      it 'links every digest on the index to its Wrapped' do
        create(:users_digest, user:, year: 2024)

        get users_digests_url

        expect(response.body).to include(users_digest_wrapped_path(2024))
      end

      it 'links the digest page to its Wrapped' do
        create(:users_digest, user:, year: 2024)

        get users_digest_url(year: 2024)

        expect(response.body).to include(users_digest_wrapped_path(2024))
      end

      context 'with a digest for the current year' do
        before do
          create(:users_digest, user:, year: 2026)
          create(:stat, user:, year: 2026, month: 11)
        end

        it 'offers a refresh in December' do
          travel_to(Time.zone.local(2026, 12, 10, 12)) do
            get users_digest_url(year: 2026)
            expect(response.body).to include(I18n.t('wrapped.digests.refresh'))

            get users_digests_url
            expect(response.body).to include(I18n.t('wrapped.digests.refresh'))
          end
        end

        it 'offers no refresh before December' do
          travel_to(Time.zone.local(2026, 11, 20, 12)) do
            get users_digest_url(year: 2026)
            expect(response.body).not_to include(I18n.t('wrapped.digests.refresh'))
          end
        end
      end

      it 'offers no refresh for a finished year' do
        create(:users_digest, user:, year: 2025)
        create(:stat, user:, year: 2025, month: 11)

        travel_to(Time.zone.local(2026, 12, 10, 12)) do
          get users_digest_url(year: 2025)
          expect(response.body).not_to include(I18n.t('wrapped.digests.refresh'))
        end
      end
    end

    describe 'DELETE /destroy' do
      let!(:digest) { create(:users_digest, user:, year: 2024) }

      it 'deletes the digest' do
        expect do
          delete users_digest_url(year: 2024)
        end.to change(Users::Digest, :count).by(-1)
      end

      it 'redirects with success notice' do
        delete users_digest_url(year: 2024)

        expect(response).to redirect_to(users_digests_path)
        expect(flash[:notice]).to eq('Year-end digest for 2024 has been deleted')
      end

      it 'returns not found for non-existent digest' do
        delete users_digest_url(year: 2020)

        expect(response).to redirect_to(users_digests_path)
        expect(flash[:alert]).to eq('Digest not found')
      end

      it 'cannot delete another user digest' do
        other_user = create(:user)
        other_digest = create(:users_digest, user: other_user, year: 2023)

        delete users_digest_url(year: 2023)

        expect(response).to redirect_to(users_digests_path)
        expect(flash[:alert]).to eq('Digest not found')
        expect(other_digest.reload).to be_present
      end
    end
  end
end
