# frozen_string_literal: true

require 'rails_helper'

# rails-ujs is gone, so a link with data-method would silently send a GET. Every
# non-GET action must be a real form (or a Turbo-driven link).
RSpec.describe 'Non-GET actions without rails-ujs', type: :request do
  let(:user) { create(:user) }

  def page_html = Nokogiri::HTML(response.body)

  def delete_form(html, action)
    html.css(%(form[action="#{action}"])).find { |form| form.at_css('input[name="_method"][value="delete"]') }
  end

  it 'signs out from both navbar menus through one DELETE form that leaves Turbo out' do
    sign_in user

    get trips_path

    html = page_html
    expect(html.css('a[data-method]')).to be_empty
    form = delete_form(html, destroy_user_session_path)
    expect(form['id']).to eq('sign-out-form')
    expect(form['data-turbo']).to eq('false')
    expect(html.css('button[type="submit"][form="sign-out-form"]').size).to eq(2)
  end

  describe 'the public invitation page for a signed-in visitor' do
    let(:family) { create(:family, creator: create(:user)) }
    let(:invitation) { create(:family_invitation, family:, invited_by: family.creator, email: user.email) }

    before { sign_in user }

    it 'accepts the invitation with a POST form and signs out with a DELETE form' do
      get public_invitation_path(invitation.token)

      html = page_html
      expect(html.css('a[data-method]')).to be_empty
      accept = html.at_css(%(form[action="#{accept_family_invitation_path(token: invitation.token)}"][method="post"]))
      expect(accept.at_css('input[name="_method"]')).to be_nil
      expect(delete_form(html, destroy_user_session_path)['data-turbo']).to eq('false')
    end
  end
end
