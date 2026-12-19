# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Wrapped invitation', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user, settings: { 'timezone' => 'Europe/Berlin' }) }
  let!(:digest) { create(:users_digest, user:, year: 2026) }

  before { sign_in user }

  def invitation(path)
    get path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).at_css('[data-testid="wrapped-invitation"]')
  end

  it 'shows the same passport from December 24 through January 15 in local time' do
    travel_to Time.utc(2026, 12, 23, 22, 59)
    expect(invitation(map_v2_path)).to be_nil
    travel_to Time.utc(2026, 12, 23, 23)
    expect(invitation(map_v2_path).at_css('a')['href']).to eq(users_digest_wrapped_path(2026))
    travel_to Time.utc(2027, 1, 15, 22, 59)
    expect(invitation(insights_path).at_css('a')['href']).to eq(users_digest_wrapped_path(2026))
    travel_to Time.utc(2027, 1, 15, 23)
    expect(invitation(insights_path)).to be_nil
  end

  it 'requires a ready passport with travel data' do
    travel_to Time.utc(2026, 12, 25)
    digest.update!(generation_status: :calculating)
    expect(invitation(map_v2_path)).to be_nil
    digest.update!(generation_status: :ready, distance: 0)
    expect(invitation(insights_path)).to be_nil
  end

  it 'dismisses both invitations for this year only and preserves sharing and reminders' do
    travel_to Time.utc(2026, 12, 25)
    digest.mark_wrapped_nudged!
    digest.update_wrapped_visibility!('map' => false)
    settings = digest.sharing_settings
    path = invitation(map_v2_path).at_css('form')['action']
    patch path, as: :turbo_stream
    expect(response.body).to include('action="remove"', 'target="wrapped-invitation-2026"')
    expect(digest.reload.sharing_settings).to include(settings)
    expect(digest).not_to be_sharing_enabled
    expect(invitation(map_v2_path)).to be_nil
    expect(invitation(insights_path)).to be_nil

    travel_to Time.utc(2027, 12, 25)
    create(:users_digest, user:, year: 2027)
    expect(invitation(insights_path).at_css('a')['href']).to eq(users_digest_wrapped_path(2027))
  end

  it 'never dismisses another account’s invitation' do
    other = create(:users_digest, year: 2025)
    patch dismiss_users_digest_wrapped_path(other.year)
    expect(response).to have_http_status(:not_found)
    expect(other.reload).not_to be_wrapped_banner_dismissed
  end
end
