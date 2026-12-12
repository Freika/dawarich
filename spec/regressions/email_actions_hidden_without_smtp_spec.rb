# frozen_string_literal: true

require 'rails_helper'

# Without SMTP an instance cannot deliver mail, so nothing may offer to send one:
# the links are hidden and the endpoints refuse instead of promising an email
# that never arrives.
RSpec.describe 'Email actions without SMTP', type: :request do
  # A fresh instance sends the sign-in page to first-run setup, so an account must exist.
  let!(:user) { create(:user) }

  context 'when email is not configured' do
    before { allow(DawarichSettings).to receive(:email_configured?).and_return(false) }

    it 'leaves the password reset and unlock links off the sign-in page' do
      get new_user_session_path

      expect(response.body).not_to include(new_user_password_path)
      expect(response.body).not_to include(new_user_unlock_path)
    end

    it 'points a user who forgot the password or got locked out to the administrator' do
      get new_user_session_path

      expect(Nokogiri::HTML(response.body).text).to include(I18n.t('devise.shared.links.ask_administrator'))
    end

    it 'sends the password reset page back to sign-in' do
      get new_user_password_path

      expect(response).to redirect_to(new_user_session_path)
      expect(flash[:alert]).to eq(I18n.t('devise.email_not_configured'))
    end

    it 'does not start a password reset' do
      expect do
        post user_password_path, params: { user: { email: user.email } }
      end.not_to(change { user.reload.reset_password_token })

      expect(response).to redirect_to(new_user_session_path)
    end

    it 'sends the unlock instructions page back to sign-in' do
      get new_user_unlock_path

      expect(response).to redirect_to(new_user_session_path)
    end

    it 'does not send unlock instructions' do
      user.lock_access!(send_instructions: false)

      expect do
        post user_unlock_path, params: { user: { email: user.email } }
      end.not_to(change { user.reload.unlock_token })

      expect(response).to redirect_to(new_user_session_path)
    end

    it 'tells a user signed in through OAuth to ask the administrator for a password' do
      sign_in create(:user, provider: 'github', uid: '123')

      get edit_user_registration_path

      page_text = Nokogiri::HTML(response.body).text
      expect(page_text).to include(I18n.t('devise.registrations.edit.oauth_current_password_hint_ask_administrator'))
      expect(page_text).not_to include(I18n.t('devise.registrations.edit.oauth_current_password_hint'))
    end

    context 'when an administrator manages a user' do
      let(:admin) { create(:user, :admin) }

      before { sign_in admin }

      it 'hides the password reset button' do
        get settings_user_url(user)

        expect(response.body).not_to include(send_password_reset_settings_user_path(user))
      end

      it 'does not send a password reset' do
        expect do
          post send_password_reset_settings_user_url(user)
        end.not_to(change { user.reload.reset_password_token })

        expect(response).to redirect_to(settings_user_url(user))
        expect(flash[:alert]).to eq(I18n.t('devise.email_not_configured'))
      end
    end
  end

  context 'when email is configured' do
    before { allow(DawarichSettings).to receive(:email_configured?).and_return(true) }

    it 'offers the password reset and unlock links on the sign-in page' do
      get new_user_session_path

      expect(response.body).to include(new_user_password_path)
      expect(response.body).to include(new_user_unlock_path)
      expect(Nokogiri::HTML(response.body).text).not_to include(I18n.t('devise.shared.links.ask_administrator'))
    end

    it 'tells a user signed in through OAuth to set a password with Forgot your password' do
      sign_in create(:user, provider: 'github', uid: '123')

      get edit_user_registration_path

      hint = I18n.t('devise.registrations.edit.oauth_current_password_hint')
      expect(Nokogiri::HTML(response.body).text).to include(hint)
    end
  end
end
