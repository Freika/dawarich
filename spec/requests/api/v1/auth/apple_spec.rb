# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'POST /api/v1/auth/apple', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:verifier_double) { instance_double(Auth::VerifyAppleToken) }

  before do
    allow(Auth::VerifyAppleToken).to receive(:new).and_return(verifier_double)
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
  end

  context 'first-time Apple user' do
    before do
      allow(verifier_double).to receive(:call).and_return(
        sub: '000123.apple',
        email: 'apple@example.com',
        email_verified: 'true'
      )
    end

    it 'creates a new user in pending_payment with subscription_source none' do
      expect do
        post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
      end.to change(User, :count).by(1)

      user = User.find_by(email: 'apple@example.com')
      expect(user.status).to eq('pending_payment')
      expect(user.subscription_source).to eq('none')
      expect(user.provider).to eq('apple')
      expect(user.uid).to eq('000123.apple')
    end

    it 'returns 201 with api_key' do
      post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
      expect(response).to have_http_status(:created)
      expect(JSON.parse(response.body)).to include('api_key', 'user_id', 'email')
    end
  end

  context 'returning Apple user' do
    let!(:existing) { create(:user, email: 'apple@example.com', provider: 'apple', uid: '000123.apple') }

    before do
      allow(verifier_double).to receive(:call).and_return(
        sub: '000123.apple',
        email: 'apple@example.com'
      )
    end

    it 'returns existing user without creating a new one' do
      expect do
        post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
      end.not_to change(User, :count)

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)['user_id']).to eq(existing.id)
    end
  end

  context 'invalid token' do
    before do
      allow(verifier_double).to receive(:call).and_raise(Auth::VerifyAppleToken::InvalidToken, 'bad token')
    end

    it 'returns 401' do
      post '/api/v1/auth/apple', params: { id_token: 'invalid' }
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context 'relay email (Apple private relay)' do
    before do
      allow(verifier_double).to receive(:call).and_return(
        sub: '000999.apple',
        email: 'abc@privaterelay.appleid.com'
      )
    end

    it 'treats the relay address as the canonical email' do
      post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
      user = User.find_by(uid: '000999.apple')
      expect(user.email).to eq('abc@privaterelay.appleid.com')
    end
  end

  context 'existing user matched by email (potential ATO)' do
    let!(:existing) { create(:user, email: 'apple@example.com') }

    context 'when Apple asserts email_verified == "true" (default: verification required)' do
      before do
        allow(verifier_double).to receive(:call).and_return(
          sub: '000777.apple',
          email: 'apple@example.com',
          email_verified: 'true'
        )
      end

      it 'does NOT merge the identity; returns 202 and enqueues a verification email' do
        expect do
          post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
        end.to have_enqueued_job(Users::MailerSendingJob).with(
          existing.id, 'oauth_account_link', hash_including(:link_url, provider_label: 'Sign in with Apple')
        )

        expect(response).to have_http_status(:accepted)
        body = JSON.parse(response.body)
        expect(body['error']).to eq('verification_sent')
        expect(existing.reload.provider).to be_nil
        expect(existing.reload.uid).to be_nil
      end

      it 'rate-limited retry returns 429 verification_rate_limited with Retry-After and no second mailer' do
        freeze_time do
          # First collision seeds the rate-limit key and returns the genuine 202.
          post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
          expect(response).to have_http_status(:accepted)

          expect do
            post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
          end.not_to have_enqueued_job(Users::MailerSendingJob)

          expect(response).to have_http_status(:too_many_requests)
          expect(response.headers['Retry-After']).to eq(
            Auth::FindOrCreateOauthUser::LINK_EMAIL_RATE_LIMIT_WINDOW.to_i.to_s
          )
          body = JSON.parse(response.body)
          expect(body['error']).to eq('verification_rate_limited')
          expect(body['message']).to be_present
          expect(existing.reload.provider).to be_nil
          expect(existing.reload.uid).to be_nil
        end
      end

      it 'reports the time left in the window, not the full window, in Retry-After' do
        freeze_time do
          post '/api/v1/auth/apple', params: { id_token: 'fake_token' }

          travel 20.minutes
          post '/api/v1/auth/apple', params: { id_token: 'fake_token' }

          expect(response).to have_http_status(:too_many_requests)
          expect(response.headers['Retry-After']).to eq(40.minutes.to_i.to_s)
        end
      end
    end

    # PR-A: the legacy silent-link path (Flipper-gated in PR-B) is removed.
    # All email-collision flows go through the email-link verification path
    # tested above.

    context 'when Apple does NOT assert email_verified' do
      before do
        allow(verifier_double).to receive(:call).and_return(
          sub: '000777.apple',
          email: 'apple@example.com'
        )
      end

      it 'refuses to merge the OAuth identity and returns 403 email_not_verified' do
        post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
        expect(response).to have_http_status(:forbidden)
        body = JSON.parse(response.body)
        expect(body['error']).to eq('email_not_verified')
        expect(existing.reload.provider).to be_nil
        expect(existing.reload.uid).to be_nil
      end
    end

    context 'when Apple asserts email_verified == "false"' do
      before do
        allow(verifier_double).to receive(:call).and_return(
          sub: '000777.apple',
          email: 'apple@example.com',
          email_verified: 'false'
        )
      end

      it 'refuses to merge the OAuth identity and returns 403' do
        post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
        expect(response).to have_http_status(:forbidden)
        expect(existing.reload.provider).to be_nil
      end
    end
  end

  context 'subsequent Apple sign-in with no local record (Apple omits email)' do
    before do
      allow(verifier_double).to receive(:call).and_return(
        sub: '000888.apple',
        email: ''
      )
    end

    it 'does not create a synthetic-email user and returns a 422 with recovery instructions' do
      expect do
        post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
      end.not_to change(User, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      body = JSON.parse(response.body)
      expect(body['error']).to eq('apple_email_missing')
      expect(body['message']).to include('appleid.apple.com')
    end
  end

  context 'on a self-hosted instance' do
    before do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
      allow(verifier_double).to receive(:call).and_return(
        sub: '000444.apple',
        email: 'selfhost-apple@example.com'
      )
    end

    it 'requires the first administrator to finish setup before auto-registration' do
      post '/api/v1/auth/apple', params: { id_token: 'fake_token' }

      expect(response).to have_http_status(:forbidden)
      expect(User.unscoped).not_to exist
    end

    it 'creates the user in active status (not pending_payment)' do
      create(:user, admin: true)
      expect do
        post '/api/v1/auth/apple', params: { id_token: 'fake_token' }
      end.to change(User, :count).by(1)

      user = User.find_by(uid: '000444.apple')
      expect(user.status).to eq('active')
      expect(user.plan).to eq('pro')
      expect(user.active_until).to be > 900.years.from_now
    end
  end

  context 'returning Apple user with 2FA' do
    before do
      create(:user, email: 'apple@example.com', provider: 'apple', uid: '000123.apple',
                    otp_secret: User.generate_otp_secret, otp_required_for_login: true)
      allow(DawarichSettings).to receive(:two_factor_available?).and_return(true)
      allow(verifier_double).to receive(:call).and_return(sub: '000123.apple', email: 'apple@example.com')
    end

    it 'asks a client that can enter a code for one instead of handing out the api_key' do
      post '/api/v1/auth/apple', params: { id_token: 'fake_token' },
                                 headers: { 'X-Dawarich-Client-Capabilities' => 'otp_challenge' }

      expect(response).to have_http_status(:accepted)
      body = JSON.parse(response.body)
      expect(body['two_factor_required']).to be(true)
      expect(body).not_to have_key('api_key')
    end

    it 'requires OTP when the client announces only unrelated capabilities' do
      post '/api/v1/auth/apple', params: { id_token: 'fake_token' },
                                 headers: { 'X-Dawarich-Client-Capabilities' => 'other' }

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body).to include('two_factor_required' => true, 'challenge_token' => be_present)
      expect(response.parsed_body).not_to have_key('api_key')
    end
  end
end
