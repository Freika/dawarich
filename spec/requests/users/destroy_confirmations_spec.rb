# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Users::DestroyConfirmations', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:token) { Users::IssueDestroyToken.new(user).call }

  before { Rails.cache.clear }

  def create_family_with_another_member
    family = create(:family, creator: user)
    create(:family_membership, family: family, user: user, role: :owner)
    create(:user).tap { |member| create(:family_membership, family: family, user: member, role: :member) }
  end

  describe 'GET /users/me/destroy/confirm' do
    it 'asks for confirmation without deleting the account' do
      expect do
        get '/users/me/destroy/confirm', params: { token: token }
      end.not_to have_enqueued_job(Users::DestroyJob)

      expect(response).to have_http_status(:ok)
      expect(response.headers['Cache-Control']).to include('no-store')
      expect(user.reload.deleted_at).to be_nil

      page = Nokogiri::HTML(response.body)
      form = page.at_css("form[action='/users/me/destroy/confirm'][method='post']")
      expect(form.at_css("input[name='token']")['value']).to eq(token)
      expect(page.text).to include(user.email)
    end

    it 'leaves the link usable however often it is opened' do
      2.times { get '/users/me/destroy/confirm', params: { token: token } }

      expect { post '/users/me/destroy/confirm', params: { token: token } }
        .to change { user.reload.deleted_at }.from(nil)
    end

    it 'disables the delete button once pressed, so a double click cannot report the link as already used' do
      get '/users/me/destroy/confirm', params: { token: token }

      expect(Nokogiri::HTML(response.body).at_css('form button[data-disable-with]')).to be_present
    end

    it 'speaks the language of the account, like the email that led here' do
      user.update!(settings: user.settings.merge('locale' => 'de'))

      get '/users/me/destroy/confirm', params: { token: token }
      expect(Nokogiri::HTML(response.body).at_css('html')['lang']).to eq('de')

      post '/users/me/destroy/confirm', params: { token: token }
      expect(flash[:notice]).to eq(
        I18n.t('controllers.users.destroy_confirmations.your_account_has_been_scheduled_for_deletion_we_are_sorry',
               locale: :de)
      )
      follow_redirect!
      expect(Nokogiri::HTML(response.body).at_css('html')['lang']).to eq('de')
    end

    it 'keeps a language the reader picked over the language of the account' do
      user.update!(settings: user.settings.merge('locale' => 'de'))

      get '/users/me/destroy/confirm', params: { token: token, locale: 'fr' }
      expect(Nokogiri::HTML(response.body).at_css('html')['lang']).to eq('fr')

      get '/users/me/destroy/confirm', params: { token: token }
      expect(Nokogiri::HTML(response.body).at_css('html')['lang']).to eq('fr')
    end

    it 'keeps a signed-in user signed in' do
      sign_in user

      get '/users/me/destroy/confirm', params: { token: token }
      get edit_user_registration_path

      expect(response).to have_http_status(:ok)
    end

    it 'rejects a link that was already used' do
      post '/users/me/destroy/confirm', params: { token: token }
      # A deleted account fails verification anyway; restoring it isolates the replay check.
      User.unscoped.where(id: user.id).update_all(deleted_at: nil)

      get '/users/me/destroy/confirm', params: { token: token }

      expect(response).to redirect_to(new_user_session_path)
      expect(flash[:alert]).to match(/already been used/i)
    end

    it 'rejects an invalid token' do
      get '/users/me/destroy/confirm', params: { token: 'not-a-real-token' }

      expect(response).to redirect_to(new_user_session_path)
      expect(flash[:alert]).to match(/invalid|expired/i)
    end

    it 'explains why the owner of a family with other members cannot delete the account' do
      create_family_with_another_member

      get '/users/me/destroy/confirm', params: { token: token }

      expect(response).to redirect_to(new_user_session_path)
      expect(flash[:alert]).to match(/family/i)
    end
  end

  describe 'POST /users/me/destroy/confirm' do
    it 'soft-deletes the user and queues hard deletion on a valid token' do
      expect do
        post '/users/me/destroy/confirm', params: { token: token }
      end.to have_enqueued_job(Users::DestroyJob).with(user.id)

      expect(user.reload.deleted_at).to be_present
      expect(response).to redirect_to(new_user_session_path)
      expect(flash[:notice]).to match(/scheduled for deletion/i)
    end

    it 'accepts the form exactly as the page renders it, with CSRF protection on' do
      allow_any_instance_of(ActionController::Base).to receive(:allow_forgery_protection).and_return(true)

      get '/users/me/destroy/confirm', params: { token: token }
      form = Nokogiri::HTML(response.body).at_css("form[action='/users/me/destroy/confirm']")
      fields = form.css('input[name]').to_h { |input| [input['name'], input['value']] }
      post form['action'], params: fields, headers: { 'Origin' => 'http://www.example.com' }

      expect(fields).to include('authenticity_token')
      expect(user.reload.deleted_at).to be_present
    end

    it 'rejects a replayed token (atomic single-use)' do
      post '/users/me/destroy/confirm', params: { token: token }

      post '/users/me/destroy/confirm', params: { token: token }

      expect(response).to redirect_to(new_user_session_path)
      expect(flash[:alert]).to match(/already been used/i)
    end

    it 'rejects a token with the wrong purpose' do
      payload = { user_id: user.id, purpose: 'something_else', jti: SecureRandom.uuid,
                  iat: Time.now.to_i, exp: 1.hour.from_now.to_i }
      wrong_token = JWT.encode(payload, ENV.fetch('JWT_SECRET_KEY'), 'HS256')

      post '/users/me/destroy/confirm', params: { token: wrong_token }

      expect(user.reload.deleted_at).to be_nil
      expect(response).to redirect_to(new_user_session_path)
    end

    it 'rejects a link that expired while the page was open' do
      get '/users/me/destroy/confirm', params: { token: token }

      travel_to(61.minutes.from_now) { post '/users/me/destroy/confirm', params: { token: token } }

      expect(user.reload.deleted_at).to be_nil
      expect(flash[:alert]).to match(/invalid|expired/i)
    end

    it 'does not consume the token when family ownership blocks deletion' do
      member = create_family_with_another_member

      post '/users/me/destroy/confirm', params: { token: token }
      expect(user.reload.deleted_at).to be_nil
      expect(response).to redirect_to(new_user_session_path)
      expect(flash[:alert]).to match(/family/i)

      member.destroy
      post '/users/me/destroy/confirm', params: { token: token }
      expect(user.reload.deleted_at).to be_present
    end
  end
end
