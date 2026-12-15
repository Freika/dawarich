# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Family::Invitations', type: :request do
  let(:user) { create(:user) }
  let(:family) { create(:family, creator: user) }
  let!(:membership) { create(:family_membership, user: user, family: family, role: :owner) }
  let(:invitation) { create(:family_invitation, family: family, invited_by: user) }

  describe 'GET /family/invitations' do
    before { sign_in user }

    it 'shows pending invitations' do
      invitation # create the invitation
      get '/family/invitations'
      expect(response).to have_http_status(:ok)
    end

    it 'leaves the cancel link to a confirmed Turbo delete' do
      invitation
      get '/family/invitations'
      link = Nokogiri::HTML(response.body).at_css(%(a[href="#{family_invitation_path(invitation.token)}"]))
      expect(link['data-turbo-method']).to eq('delete')
      expect(link['data-turbo-confirm']).to eq(I18n.t('family_invitations.index.cancel_confirm'))
      expect(link['data-method']).to be_nil
    end

    context 'when user is not in the family' do
      let(:outsider) { create(:user) }

      before { sign_in outsider }

      it 'redirects to families index' do
        get '/family/invitations'
        expect(response).to redirect_to(new_family_path)
      end
    end

    context 'when not authenticated' do
      before { sign_out user }

      it 'redirects to login' do
        get '/family/invitations'
        expect(response).to redirect_to(new_user_session_path)
      end
    end
  end

  describe 'GET /invitations/:token (public invitation view)' do
    context 'when invitation is valid and pending' do
      it 'shows the invitation without authentication' do
        get "/invitations/#{invitation.token}"
        expect(response).to have_http_status(:ok)
      end
    end

    context 'with the Dawarich app' do
      it 'offers a link that opens the invitation in the app' do
        get "/invitations/#{invitation.token}"

        link = Nokogiri::HTML(response.body).at_css('a[href^="dawarich://invite?"]')
        expect(link).to be_present
        query = Rack::Utils.parse_query(URI.parse(link['href']).query)
        expect(query).to eq('server' => 'http://www.example.com', 'token' => invitation.token)
        expect(link.text.strip).to eq(I18n.t('family.invitations.show.open_in_the_dawarich_app'))
      end

      it 'offers the link to a signed-in visitor too' do
        sign_in create(:user)

        get "/invitations/#{invitation.token}"

        expect(response.body).to include('dawarich://invite?')
      end
    end

    context 'when invitation is expired' do
      before { invitation.update!(expires_at: 1.day.ago) }

      it 'redirects with error message' do
        get "/invitations/#{invitation.token}"
        expect(response).to redirect_to(root_path)
        follow_redirect! while response.redirect?
        expect(response.body).to include('This invitation has expired')
      end
    end

    context 'when invitation is not pending' do
      before { invitation.update!(status: :accepted) }

      it 'redirects with error message' do
        get "/invitations/#{invitation.token}"
        expect(response).to redirect_to(root_path)
        follow_redirect! while response.redirect?
        expect(response.body).to include('This invitation is no longer valid')
      end
    end

    context 'when invitation does not exist' do
      it 'returns not found' do
        get '/invitations/invalid-token'
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe 'POST /family/invitations' do
    before { sign_in user }

    context 'with valid email' do
      let(:valid_params) do
        { family_invitation: { email: 'newuser@example.com' } }
      end

      it 'creates a new invitation' do
        expect do
          post '/family/invitations', params: valid_params
        end.to change(Family::Invitation, :count).by(1)
      end

      it 'redirects with success message' do
        post '/family/invitations', params: valid_params
        expect(response).to redirect_to(family_path)
        follow_redirect! while response.redirect?
        expect(response.body).to include('Invitation sent successfully!')
      end
    end

    context 'with duplicate email' do
      let(:duplicate_params) do
        { family_invitation: { email: invitation.email } }
      end

      it 'does not create a duplicate invitation' do
        invitation # create the existing invitation
        expect do
          post '/family/invitations', params: duplicate_params
        end.not_to change(Family::Invitation, :count)
      end

      it 'redirects with error message' do
        invitation # create the existing invitation
        post '/family/invitations', params: duplicate_params
        expect(response).to redirect_to(family_path)
        follow_redirect! while response.redirect?
        expect(response.body).to include('Invitation already sent to this email')
      end
    end

    context 'on cloud after ten invitations within an hour' do
      before do
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
        user.update!(plan: :family, active_until: 1.year.from_now)
        family.update!(access_until: 1.year.from_now)
      end

      it 'refuses the eleventh with an alert' do
        10.times { |i| post '/family/invitations', params: { family_invitation: { email: "r#{i}@example.com" } } }

        expect do
          post '/family/invitations', params: { family_invitation: { email: 'eleventh@example.com' } }
        end.not_to(change { Family::Invitation.where(email: 'eleventh@example.com').count })
        expect(response).to redirect_to(family_path)
        expect(flash[:alert]).to eq('Too many invitations, try again later.')
      end
    end

    context 'when user is not the owner' do
      before { membership.update!(role: :member) }

      it 'redirects due to authorization failure' do
        post '/family/invitations', params: {
          family_invitation: { email: 'test@example.com' }
        }
        expect(response).to have_http_status(:see_other)
        expect(flash[:alert]).to include('not authorized')
      end
    end

    context 'when user is not in the family' do
      let(:outsider) { create(:user) }

      before { sign_in outsider }

      it 'redirects to families index' do
        post '/family/invitations', params: {
          family_invitation: { email: 'test@example.com' }
        }
        expect(response).to redirect_to(new_family_path)
      end
    end

    context 'when not authenticated' do
      before { sign_out user }

      it 'redirects to login' do
        post '/family/invitations', params: {
          family_invitation: { email: 'test@example.com' }
        }
        expect(response).to redirect_to(new_user_session_path)
      end
    end
  end

  describe 'DELETE /family/invitations/:id' do
    before { sign_in user }

    it 'cancels the invitation' do
      delete "/family/invitations/#{invitation.token}"
      invitation.reload
      expect(invitation.status).to eq('cancelled')
    end

    it 'redirects with success message' do
      delete "/family/invitations/#{invitation.token}"
      expect(response).to redirect_to(family_path)
      follow_redirect! while response.redirect?
      expect(response.body).to include('Invitation cancelled')
    end

    context 'when user is not the owner' do
      before { membership.update!(role: :member) }

      it 'redirects due to authorization failure' do
        delete "/family/invitations/#{invitation.token}"
        expect(response).to have_http_status(:see_other)
        expect(flash[:alert]).to include('not authorized')
      end
    end

    context 'when user is not in the family' do
      let(:outsider) { create(:user) }

      before { sign_in outsider }

      it 'redirects to families index' do
        delete "/family/invitations/#{invitation.token}"
        expect(response).to redirect_to(new_family_path)
      end
    end

    context 'when not authenticated' do
      before { sign_out user }

      it 'redirects to login' do
        delete "/family/invitations/#{invitation.token}"
        expect(response).to redirect_to(new_user_session_path)
      end
    end
  end

  describe 'invitation workflow integration' do
    let(:invitee) { create(:user) }

    it 'completes full invitation acceptance workflow' do
      # 1. Owner creates invitation
      sign_in user
      post '/family/invitations', params: {
        family_invitation: { email: invitee.email }
      }
      expect(response).to redirect_to(family_path)

      created_invitation = Family::Invitation.last
      expect(created_invitation.email).to eq(invitee.email)

      # 2. Invitee views public invitation page
      sign_out user
      get "/invitations/#{created_invitation.token}"
      expect(response).to have_http_status(:ok)

      # 3. Invitee accepts invitation
      sign_in invitee
      post accept_family_invitation_path(token: created_invitation.token)
      expect(response).to redirect_to(family_path)

      # 4. Verify invitee is now in family
      expect(invitee.reload.family).to eq(family)
      expect(created_invitation.reload.status).to eq('accepted')
    end
  end

  describe 'the public invitation page after the family period ends' do
    before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

    let(:owner) do
      create(:user, plan: :family, status: :active, active_until: 1.year.from_now, skip_auto_trial: true)
    end
    let(:lapsed_family) { create(:family, creator: owner, access_until: 1.day.ago) }
    let!(:owner_seat) { create(:family_membership, :owner, user: owner, family: lapsed_family) }
    let(:invite) { create(:family_invitation, family: lapsed_family, invited_by: owner) }

    it 'warns the invitee instead of offering a join that would be refused' do
      get public_invitation_path(invite.token)

      expect(response.body).to include(
        CGI.escapeHTML(I18n.t('family.invitations.show.this_family_s_plan_is_currently_inactive_you_can_accept'))
      )
    end

    it 'does not offer the app link' do
      get public_invitation_path(invite.token)

      expect(response.body).not_to include('dawarich://invite')
    end
  end
end
