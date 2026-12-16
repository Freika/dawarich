# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Settings API key access', type: :request do
  let(:user) { create(:user) }
  let(:other) { create(:user) }

  it 'requires authentication' do
    get settings_api_key_path
    expect(response).to redirect_to(new_user_session_path)
    post settings_api_key_path
    expect(response).to redirect_to(new_user_session_path)
  end

  it 'never reveals a key on GET, on missing credentials, or on wrong passwords' do
    sign_in user
    get settings_api_key_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('autocomplete="current-password"')
    expect(response.body).not_to include(user.api_key)
    expect(response.body).not_to include('<script')

    [nil, 'incorrect'].each do |password|
      post settings_api_key_path, params: { current_password: password }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).not_to include(user.api_key)
    end
  end

  it 'delivers the QR and tracker links only in the confirmed, uncached document' do
    sign_in user
    post settings_api_key_path, params: { current_password: user.password }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(user.api_key, '<svg', 'OwnTracks', 'Overland')
    expect(response.body).not_to include('<script')
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.headers['Content-Security-Policy']).to include("default-src 'none'")
    expect(response.headers['Referrer-Policy']).to eq('no-referrer')
    get settings_api_key_path
    expect(response.body).not_to include(user.api_key)
  end

  it 'limits password attempts per user' do
    sign_in user
    6.times { post settings_api_key_path, params: { current_password: 'wrong' } }
    expect(response).to have_http_status(:too_many_requests)
  end

  it 'requires a new login for a provider account without a fresh session' do
    user.update!(provider: 'github', uid: '12345')
    sign_in user
    post settings_api_key_path
    expect(response).to have_http_status(:forbidden)
    expect(response.body).to include(reauthenticate_settings_api_key_path)
    post reauthenticate_settings_api_key_path
    expect(response).to redirect_to(new_user_session_path)
    get settings_api_key_path
    expect(response).to redirect_to(new_user_session_path)
  end

  it 'accepts a fresh password login for an account linked to a provider' do
    user.update!(provider: 'github', uid: '12345')
    sign_in user
    post reauthenticate_settings_api_key_path
    post user_session_path, params: { user: { email: user.email, password: user.password } }
    expect(response).to redirect_to(settings_api_key_path)
    post settings_api_key_path
    expect(response.body).to include(user.api_key)
  end

  it 'rejects access to another account for ordinary users' do
    sign_in user
    post settings_api_key_path(user_id: other.id), params: { current_password: user.password }
    expect(response).to have_http_status(:forbidden)
  end

  it 'allows only self-hosted admins with their own password to reveal a managed key' do
    admin = create(:user, :admin)
    sign_in admin
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    post settings_api_key_path(user_id: other.id), params: { current_password: admin.password }
    expect(response).to have_http_status(:forbidden)

    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
    post settings_api_key_path(user_id: other.id), params: { current_password: other.password }
    expect(response).to have_http_status(:unprocessable_content)
    post settings_api_key_path(user_id: other.id), params: { current_password: admin.password }
    expect(response.body).to include(other.api_key)
    expect(response.body).not_to include(admin.api_key)
  end
end
