# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'POST /analytics/first_map_view', type: :request do
  let(:user) { create(:user, :analytics_consented) }
  let(:viewed_at) { Time.zone.parse('2026-03-15 12:00') }
  let(:period) { { start_at: '2026-03-01T00:00:00Z', end_at: '2026-03-31T23:59:59Z' } }

  def post_view(params = period)
    post analytics_first_map_view_path, params:, as: :json
    response.parsed_body
  end

  # An upload whose outcome was import_succeeded, with one point at timestamp.
  def succeeded_upload(owner: user, timestamp: viewed_at, recorded_at: Time.current)
    import = create(:import, user: owner, status: :completed)
    create(:point, user: owner, import:, timestamp: timestamp.to_i)
    AnalyticsEvent.record(user: owner, event: :import_succeeded, dedup_key: "import_succeeded:#{import.id}",
                          upload_id: import.id).update!(created_at: recorded_at)
    import
  end

  def token(import)
    Analytics::Upload.token(import.id)
  end

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    sign_in user
  end

  it 'records the first view of the points of an upload, and is then done' do
    upload = succeeded_upload

    expect(post_view).to eq('recorded' => [token(upload)], 'pending' => false)
    expect(AnalyticsEvent.event_first_map_data_viewed.sole).to have_attributes(user_id: user.id, upload_id: upload.id)
    expect(AnalyticsEvent.event_first_map_data_viewed.sole.properties).to eq('upload_id' => token(upload))
  end

  it 'records each upload once' do
    succeeded_upload
    post_view

    expect(post_view).to eq('recorded' => [], 'pending' => false)
    expect(AnalyticsEvent.event_first_map_data_viewed.count).to eq(1)
  end

  it 'records a later upload of the same account on its own' do
    succeeded_upload
    post_view
    later = succeeded_upload(timestamp: viewed_at + 1.day)

    expect(post_view).to eq('recorded' => [token(later)], 'pending' => false)
  end

  it 'keeps waiting when the loaded period holds none of the upload’s points' do
    succeeded_upload(timestamp: viewed_at + 2.months)

    expect(post_view).to eq('recorded' => [], 'pending' => true)
    expect(AnalyticsEvent.event_first_map_data_viewed).to be_empty
  end

  it 'does not count points of another upload in the period' do
    succeeded_upload(timestamp: viewed_at + 2.months)
    create(:point, user:, import: create(:import, user:), timestamp: viewed_at.to_i)

    expect(post_view).to eq('recorded' => [], 'pending' => true)
  end

  it 'records nothing for an upload that has no import_succeeded' do
    create(:point, user:, import: create(:import, user:, status: :completed), timestamp: viewed_at.to_i)

    expect(post_view).to eq('recorded' => [], 'pending' => false)
  end

  it 'stops waiting for an upload that succeeded too long ago' do
    succeeded_upload(recorded_at: 31.days.ago)

    expect(post_view).to eq('recorded' => [], 'pending' => false)
  end

  it 'does not count another user’s upload' do
    succeeded_upload(owner: create(:user))

    expect(post_view).to eq('recorded' => [], 'pending' => false)
  end

  it 'does not count imported points a Lite user cannot see' do
    lite = create(:user, :lite_plan, :analytics_consented)
    succeeded_upload(owner: lite, timestamp: 2.years.ago)
    sign_in lite

    expect(post_view(start_at: 3.years.ago.iso8601, end_at: Time.current.iso8601))
      .to eq('recorded' => [], 'pending' => true)
  end

  it 'stops waiting once the user withdraws consent' do
    succeeded_upload
    user.update!(product_analytics_consent: false)

    expect(post_view).to eq('recorded' => [], 'pending' => false)
    expect(AnalyticsEvent.event_first_map_data_viewed).to be_empty
  end

  it 'rejects a request without a valid period' do
    post analytics_first_map_view_path, params: { start_at: 'nope' }, as: :json

    expect(response).to have_http_status(:bad_request)
  end

  it 'is not available on self-hosted instances' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

    post analytics_first_map_view_path, params: period, as: :json

    expect(response).to have_http_status(:not_found)
  end
end
