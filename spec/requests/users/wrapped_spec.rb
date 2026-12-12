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

      it 'offers the dawarich.app Wrapped link as the sticker link' do
        create(:users_digest, :with_sharing_enabled, user: user, year: 2025)

        get users_digest_wrapped_path(2025)

        expect(response.body).to include(
          'https://dawarich.app/wrapped?utm_source=wrapped&amp;utm_medium=self_hosted&amp;utm_campaign=wrapped_2026'
        )
      end
    end
  end

  describe 'GET /users/digests/:year/wrapped/:scene.png' do
    before { allow(SvgRasterizer).to receive(:call).and_return('PNG') }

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
