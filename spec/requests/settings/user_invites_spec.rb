# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Administrator invitation links', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:admin) { create(:user, :admin) }
  let(:email) { 'invitee@example.org' }
  let(:invitee) { User.find_by!(email:) }

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
    allow(DawarichSettings).to receive(:registration_enabled?).and_return(false)
    allow(DawarichSettings).to receive(:email_configured?).and_return(false)
  end

  def invite
    post invite_settings_users_path, params: { user: { email:, admin: true, password: 'IgnoreThis123!' } }
  end

  def invite_token
    url = Nokogiri::HTML(response.body).at_css('#invitation-link').text
    Rack::Utils.parse_query(URI(url).query).fetch('reset_password_token')
  end

  def redeem(token, password)
    put user_password_path,
        params: { user: { reset_password_token: token, password:, password_confirmation: password } }
  end

  it 'allows a new non-admin to set their own password once with registration and SMTP disabled' do
    sign_in admin
    get settings_users_path
    expect(response.body).to include(invite_settings_users_path)
    expect { invite }.to change(User, :count).by(1)
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(invitee).not_to be_admin
    expect(invitee.valid_password?('IgnoreThis123!')).to be(false)
    token = invite_token
    expect(invitee.reset_password_token).not_to eq(token)
    get settings_users_path
    expect(response.body).not_to include(token)

    sign_out admin
    get edit_user_password_path(reset_password_token: token)
    expect(response).to have_http_status(:ok)
    redeem(token, 'ChosenByInvitee123!')
    expect(invitee.reload.valid_password?('ChosenByInvitee123!')).to be(true)
    expect(invitee.reset_password_token).to be_nil
    sign_out invitee
    redeem(token, 'DifferentPassword456!')
    expect(invitee.reload.valid_password?('ChosenByInvitee123!')).to be(true)
  end

  it 'hides password invitations and rejects direct requests on OIDC-only installations' do
    allow(DawarichSettings).to receive(:oidc_enabled?).and_return(true)
    stub_const('ALLOW_EMAIL_PASSWORD_LOGIN', false)
    sign_in admin
    get settings_users_path
    expect(response.body).not_to include('invite_user', invite_settings_users_path)
    expect { invite }.not_to change(User, :count)
    expect(response).to have_http_status(:forbidden)
  end

  it 'allows invitations when OIDC and password login coexist' do
    allow(DawarichSettings).to receive(:oidc_enabled?).and_return(true)
    stub_const('ALLOW_EMAIL_PASSWORD_LOGIN', true)
    sign_in admin
    expect { invite }.to change(User, :count).by(1)
    expect(invite_token).to be_present
  end

  it 'expires at the normal password reset deadline' do
    sign_in admin
    invite
    token = invite_token
    sign_out admin
    travel User.reset_password_within + 1.minute do
      redeem(token, 'ExpiredPassword123!')
      expect(invitee.reload.valid_password?('ExpiredPassword123!')).to be(false)
    end
  end

  it 'never issues a fresh link for an existing email address' do
    sign_in admin
    invite
    expect { invite }.not_to(change { invitee.reload.reset_password_token })
    expect(response).to redirect_to(settings_users_url)
  end

  it 'denies anonymous and regular users' do
    expect { invite }.not_to change(User, :count)
    sign_in create(:user)
    expect { invite }.not_to change(User, :count)
  end

  it 'is unavailable in the cloud even for administrators' do
    sign_in admin
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    expect { invite }.not_to change(User, :count)
  end
end
