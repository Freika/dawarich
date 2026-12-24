# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Users::Wrapped', type: :request do
  let(:user) { create(:user) }

  before { sign_in user }

  describe 'GET /users/digests/:year/wrapped' do
    it 'renders scenes for an eligible digest' do
      create(:users_digest, user: user, year: 2025)

      get users_digest_wrapped_path(2025)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-controller="wrapped"')
      expect(response.body).to include(I18n.t('wrapped.scenes.summary.title'))
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('.pp-share-row')['data-testid']).to eq('wrapped-scene-row-summary')
      expect(page.at_css('.pp-stamps').text).not_to include('Berlin')
      expect(page.at_css('.pp-entries').text).to include('Berlin')
    end

    it 'fills legacy stamp dates in the background without replacing the existing digest' do
      digest = create(:users_digest, user:, year: 2025, travel_patterns: { 'visited_country_codes' => %w[DE] })
      create(:point, user:, country_name: 'Germany', timestamp: Time.utc(2025, 6, 12, 12).to_i)
      job = Users::Digests::Yearly::EntryDatesJob
      allow(job).to receive(:perform_later)

      get users_digest_wrapped_path(2025)
      expect(job).to have_received(:perform_later).with(user.id, digest.id)
      job.perform_now(user.id, digest.id)
      expect(digest.reload.visited_country_codes).to eq(%w[DE])

      get users_digest_wrapped_path(2025)
      expect(job).to have_received(:perform_later).once
      expect(response.body).to include('12.06.2025')
    end

    it 'prints known dates and gives the owner a dedicated awards spread' do
      create(:users_digest, user:, year: 2025,
             travel_patterns: { 'first_entry_dates' => { 'Germany' => '2025-04-02' } })
      Achievements::Progress.exploration_for(user).update!(state: { 'earned' => { 'DE' => '2025-04-02T18:00:00Z' } })

      get users_digest_wrapped_path(2025)

      page = Nokogiri::HTML(response.body)
      expect(page.css('.pp-stamp time').map(&:text)).to eq(['02.04.2025'])
      expect(page.css('.pp-stamp span.pp-stamp__year').map(&:text)).to eq(%w[2025 2025])
      spread = page.at_css('[data-testid="wrapped-scene-achievements"]')
      expect(spread.css('.pp-page').size).to eq(2)
      expect(spread.at_css('.pp-prize .ach-spectral .card-title').text).to eq('Germany')
      expect(spread.at_css('.pp-prize [data-achievement-card-key-value="country_de"]')).to be_present
      expect(spread.at_css('.ach-modal')).to be_present
      expect(spread.at_css('.pp-awards__total strong').text).to eq('1')
    end

    it 'spans the first two numbered leaves with a single map before the stamps' do
      create(:users_digest, user:, year: 2025, travel_patterns: { 'visited_country_codes' => %w[CA JP] })
      allow(Users::Digests::Wrapped::WorldMap).to receive(:paths)
        .and_return('CA' => 'M-130 -65L-80 -45Z', 'JP' => 'M130 -40L140 -32Z')

      get users_digest_wrapped_path(2025)

      page = Nokogiri::HTML(response.body)
      expect(page.css('#pp-map > .pp-page').size).to eq(2)
      maps = page.css('#pp-map > .pp-map svg.pp-map__svg')
      expect(maps.size).to eq(1)
      _left, _top, width, height = maps.first['data-focus-view-box'].split.map(&:to_f)
      expect(width / height).to be <= 2.5
      expect(page.css('#pp-map .pp-page__number [aria-hidden]').map(&:text)).to eq(%w[01 02])
      pairs = page.css('.pp-spread--pair')
      expect(pairs.size).to eq(2)
      expect(pairs.first.css('.pp-stamps, .pp-entries').map { |list| list['class'] }).to eq(%w[pp-stamps pp-entries])
      expect(pairs.last.css('.pp-months').size).to eq(1)
      expect(pairs.last.css('.pp-log__summary').size).to eq(1)
      expect(pairs.css('.pp-page__number [aria-hidden]').map(&:text)).to eq(%w[03 04 05 06])
      expect(pairs.at_css('.pp-page__number .sr-only').text).to eq(I18n.t('wrapped.passport.page', number: 3))
      expect(page.at_css('.pp-compass circle[fill="url(#pp-compass-foil)"]')).to be_present
      gradients = page.css('#pp-map [data-passport-target="spectrum"]')
      expect(gradients.map { |node| node['id'] }).to contain_exactly('pp-ocean', 'pp-copper', 'pp-compass')
      expect(gradients.map { |node| node['gradienttransform'] }.uniq).to eq(['rotate(8 150 130)'])
      expect(maps.first.css('path.pp-land--visited').map { |path| path['data-code'] }).to contain_exactly('CA', 'JP')
    end

    it 'finishes an odd set of pages with an unnumbered decorative endpaper' do
      create(:users_digest, user:, year: 2025, year_over_year: {},
             travel_patterns: { 'visited_country_codes' => %w[DE] })
      allow(Users::Digests::Wrapped::WorldMap).to receive(:paths).and_return('DE' => 'M1 1L2 2Z')

      get users_digest_wrapped_path(2025)

      last = Nokogiri::HTML(response.body).css('.pp-spread--pair').last
      expect(last.css('.pp-page').size).to eq(2)
      expect(last.at_css('.pp-endpaper')['aria-hidden']).to eq('true')
      expect(last.css('.pp-page__number [aria-hidden]').map(&:text)).to eq(['05'])
    end

    it 'shows the not-enough-data state when no countries were resolved' do
      create(:users_digest, user: user, year: 2025, toponyms: [])

      get users_digest_wrapped_path(2025)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t('wrapped.show.not_enough_data'))
      expect(response.body).not_to include(I18n.t('wrapped.scenes.summary.title'))
    end

    it "does not serve another user's digest" do
      other = create(:users_digest, year: 2025)

      get users_digest_wrapped_path(other.year)

      expect(response).to redirect_to(users_digests_path)
    end

    it 'shows a scene hidden from the public but offers no card for it' do
      digest = create(:users_digest, user: user, year: 2025)
      digest.update_wrapped_visibility!('distance' => false)

      get users_digest_wrapped_path(2025)

      expect(response.body).to include(I18n.t('wrapped.scenes.distance.title'))
      expect(response.body).not_to include(users_digest_wrapped_image_path(2025, :distance))
      expect(response.body).to include(users_digest_wrapped_image_path(2025, :summary))
    end

    it 'renders the share panel with a toggle for every visibility key' do
      create(:users_digest, user: user, year: 2025)

      get users_digest_wrapped_path(2025)

      Users::Digest::WRAPPED_VISIBILITY_DEFAULTS.each_key do |key|
        expect(response.body).to include(%(name="visibility[#{key}]"))
      end
      panel = Nokogiri::HTML(response.body)
      %w[dates achievements].each do |key|
        checkbox = panel.at("#wrapped_visibility_#{key}")
        expect(checkbox).to be_present
        expect(checkbox['checked']).to be_nil
      end
      expect(response.body).to include(I18n.t('wrapped.panel.never_shared'))
      expect(response.body).to include(sharing_users_digest_path(year: 2025))
    end

    context 'when sharing is enabled on Cloud' do
      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

      it 'offers the public digest link as the sticker link' do
        digest = create(:users_digest, :with_sharing_enabled, user: user, year: 2025)

        get users_digest_wrapped_path(2025)

        expect(response.body).to include(shared_users_digest_url(digest.sharing_uuid))
        expect(response.body).to include(I18n.t('wrapped.panel.sticker_hint'))
      end
    end

    context 'when self-hosted' do
      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

      it 'warns when visibility edits affect an existing public digest and links to its settings' do
        digest = create(:users_digest, :with_sharing_enabled, user: user, year: 2025)
        get users_digest_wrapped_path(2025)
        panel = Nokogiri::HTML(response.body).at('[data-testid="wrapped-share-panel"]')
        expect(panel.at('[data-testid="wrapped-active-digest"] a')['href']).to eq(users_digest_path(year: 2025))
        expect(panel.at('label[for="wrapped_visibility_time_by_country"]').text).to include('requires the map')

        digest.disable_sharing!
        get users_digest_wrapped_path(2025)
        expect(response.body).not_to include('wrapped-active-digest')
      end

      it 'offers the instance public digest link as the sticker link' do
        digest = create(:users_digest, :with_sharing_enabled, user: user, year: 2025)

        get users_digest_wrapped_path(2025)

        link = Nokogiri::HTML(response.body).at('#wrapped_link')['value']
        expect(link).to eq(shared_users_digest_url(digest.sharing_uuid))
        expect(link).not_to include('dawarich.app')
        expect(response.body).to include(I18n.t('wrapped.panel.sticker_hint'))

        get link
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('data-testid="wrapped-public"')
      end

      it 'shows the public-link toggle and new-link button for a public digest' do
        create(:users_digest, :with_sharing_enabled, user: user, year: 2025)

        get users_digest_wrapped_path(2025)

        page = Nokogiri::HTML(response.body)
        expect(page.at('#wrapped_enabled')).to be_present
        expect(page.at('#wrapped_enabled')['checked']).to be_present
        expect(page.at('[data-testid="wrapped-new-link"]')).to be_present
      end

      it 'shows an unchecked public-link toggle when the digest is private' do
        create(:users_digest, user: user, year: 2025)

        get users_digest_wrapped_path(2025)

        page = Nokogiri::HTML(response.body)
        expect(page.at('#wrapped_enabled')).to be_present
        expect(page.at('#wrapped_enabled')['checked']).to be_nil
        expect(page.at('#wrapped-sharing-notice')).to be_present
        expect(page.at('label[for="wrapped_enabled"]').text).to include('until you revoke it')
        expect(page.at('[data-testid="wrapped-new-link"]')).to be_nil
        expect(page.at('#wrapped_link')).to be_nil
        expect(response.body).to include(I18n.t('wrapped.panel.link_disabled'))
      end
    end
  end

  describe 'GET /users/digests/:year/wrapped/:scene.png' do
    before { allow(SvgRasterizer).to receive(:call).and_return('PNG') }

    def summary_url
      get users_digest_wrapped_path(2025)
      Nokogiri::HTML(response.body).at('#wrapped-actions-summary button')['data-wrapped-url-param']
    end

    it 'rejects a stale download after switching accounts in another tab' do
      create(:users_digest, user:, year: 2025)
      url = summary_url
      other = create(:users_digest, year: 2025)
      sign_in other.user

      get url
      expect(response).to have_http_status(:not_found)
      expect(SvgRasterizer).not_to have_received(:call)
    end

    it 'requires a fresh download URL after visibility changes' do
      digest = create(:users_digest, user:, year: 2025)
      url = summary_url
      digest.update_wrapped_visibility!('city_names' => true)

      get url
      expect(response).to have_http_status(:not_found)
      get summary_url
      expect(response).to have_http_status(:ok)
    end

    it 'serves the owner PNG' do
      create(:users_digest, user: user, year: 2025)

      get users_digest_wrapped_image_path(2025, :summary)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('image/png')
      expect(response.body).to eq('PNG')
    end

    it 'returns not found for a scene hidden from the public' do
      digest = create(:users_digest, user: user, year: 2025)
      digest.update_wrapped_visibility!('distance' => false)

      get users_digest_wrapped_image_path(2025, :distance)

      expect(response).to have_http_status(:not_found)
    end

    it 'returns not found for a digest without enough data' do
      create(:users_digest, user: user, year: 2025, toponyms: [])

      get users_digest_wrapped_image_path(2025, :summary)

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found for another user's card" do
      create(:users_digest, year: 2025)

      get users_digest_wrapped_image_path(2025, :summary)

      expect(response).to have_http_status(:not_found)
      expect(response.body).to be_empty
    end

    it 'returns not found when the year has no digest' do
      get users_digest_wrapped_image_path(2019, :summary)

      expect(response).to have_http_status(:not_found)
      expect(response.body).to be_empty
    end
  end
end
