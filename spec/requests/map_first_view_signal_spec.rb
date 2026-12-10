# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'First map view signal on the map page', type: :request do
  let(:user) { create(:user, :analytics_consented, settings: { 'onboarding_completed' => true }) }

  def signal
    Nokogiri::HTML(response.body).at_css('[data-controller="first-map-view"]')
  end

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    sign_in user
  end

  def succeeded_upload
    import = create(:import, user:, status: :completed)
    AnalyticsEvent.record(user:, event: :import_succeeded, dedup_key: "import_succeeded:#{import.id}",
                          upload_id: import.id)
    import
  end

  it 'listens for loaded periods while an upload has not been seen on the map' do
    succeeded_upload

    get map_v2_path

    expect(signal['data-first-map-view-url-value']).to eq('/analytics/first_map_view')
  end

  it 'is absent for a user who has not allowed analytics' do
    succeeded_upload
    user.update!(product_analytics_consent: false)

    get map_v2_path

    expect(signal).to be_nil
  end

  it 'is absent before any upload succeeded' do
    create(:import, user:, status: :failed)

    get map_v2_path

    expect(signal).to be_nil
  end

  it 'is absent once every upload was seen' do
    upload = succeeded_upload
    AnalyticsEvent.record(user:, event: :first_map_data_viewed, dedup_key: "first_map_data_viewed:upload:#{upload.id}",
                          upload_id: upload.id)

    get map_v2_path

    expect(signal).to be_nil
  end
end
