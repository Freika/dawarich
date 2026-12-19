# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'First admin setup', type: :request do
  let(:params) do
    { user: { email: 'owner@example.com', password: 'a-long-password', password_confirmation: 'a-long-password' } }
  end

  context 'when a self-hosted instance has no users yet' do
    it 'sends the sign-in page to setup' do
      get new_user_session_path

      expect(response).to redirect_to(new_first_admin_setup_path)
    end

    it 'sends the sign-up page to setup' do
      get new_user_registration_path

      expect(response).to redirect_to(new_first_admin_setup_path)
    end

    it 'requires setup before ordinary web and API registration even with open signups' do
      allow(DawarichSettings).to receive(:registration_enabled?).and_return(true)
      post user_registration_path, params: params
      expect(response).to redirect_to(new_first_admin_setup_path)

      post '/api/v1/auth/register', params: params[:user]
      expect(response).to have_http_status(:forbidden)
      expect(User.unscoped).not_to exist
    end

    it 'keeps setup closed after the last account is deleted' do
      user = create(:user, admin: true)
      user.mark_as_deleted!
      get new_first_admin_setup_path
      expect(response).to redirect_to(new_user_session_path)

      Users::Destroy.new(user).call
      expect(User.unscoped).not_to exist
      expect { post first_admin_setup_path, params: params }.not_to change(User, :count)
      expect(response).to redirect_to(new_user_session_path)
    end

    it 'shows the setup form' do
      get new_first_admin_setup_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('name="user[password_confirmation]"')
    end

    it 'creates an active admin and signs them in' do
      post first_admin_setup_path, params: params

      user = User.sole
      expect(user).to have_attributes(email: 'owner@example.com', admin: true, status: 'active')
      expect(user.valid_password?('a-long-password')).to be(true)

      get edit_user_registration_path
      expect(response).to have_http_status(:ok)
    end

    it 'keeps the language picked on the setup page' do
      get new_first_admin_setup_path, params: { locale: 'de' }
      post first_admin_setup_path, params: params

      expect(User.sole.settings['locale']).to eq('de')
    end

    it 'keeps the language picked on the sign-up page that sent the visitor to setup' do
      get new_user_registration_path, params: { locale: 'de' }
      follow_redirect!
      post first_admin_setup_path, params: params

      expect(User.sole.settings['locale']).to eq('de')
    end

    # Two visitors can both pass the page check before either has created an
    # account; the check repeated under the lock must stop the second one.
    it 'creates no second admin when an account appears after the page check' do
      allow(FirstAdminSetupsController).to receive(:pending?).and_return(true)
      create(:user)

      expect { post first_admin_setup_path, params: params }.not_to change(User, :count)
      expect(response).to redirect_to(new_user_session_path)
    end

    it 'ignores an admin flag sent in the params' do
      post first_admin_setup_path, params: { user: params[:user].merge(admin: false) }

      expect(User.sole.admin).to be(true)
    end

    it 're-renders the form when the input is invalid' do
      post first_admin_setup_path,
           params: { user: params[:user].merge(password_confirmation: 'something-else') }

      expect(response).to have_http_status(:unprocessable_content)
      expect(User.count).to eq(0)
    end

    it 'keeps the health check working' do
      get '/api/v1/health'

      expect(response).to have_http_status(:ok)
    end
  end

  context 'when a user already exists' do
    before { create(:user) }

    it 'shows the sign-in page as before' do
      get new_user_session_path

      expect(response).to have_http_status(:ok)
    end

    it 'refuses the setup form' do
      get new_first_admin_setup_path

      expect(response).to redirect_to(new_user_session_path)
    end

    it 'refuses to create another admin' do
      expect { post first_admin_setup_path, params: params }.not_to change(User, :count)
      expect(response).to redirect_to(new_user_session_path)
    end
  end

  context 'on Dawarich Cloud' do
    before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

    it 'shows the sign-in page even with no users' do
      get new_user_session_path

      expect(response).to have_http_status(:ok)
    end

    it 'refuses the setup form' do
      get new_first_admin_setup_path

      expect(response).to redirect_to(new_user_session_path)
    end
  end
end
