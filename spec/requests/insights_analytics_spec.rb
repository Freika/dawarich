# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Insights analytics event', type: :request do
  let(:user) { create(:user, :analytics_consented) }

  def insights_viewed_states
    Nokogiri::HTML(response.body)
            .css('[data-controller="analytics-event"][data-analytics-event-name-value="insights_viewed"]')
            .map { |signal| JSON.parse(signal['data-analytics-event-props-value'])['state'] }
  end

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    sign_in user
  end

  it 'reports an empty screen' do
    get insights_path

    expect(insights_viewed_states).to eq(['empty'])
  end

  it 'reports a screen with statistics for the selected period' do
    create(:stat, user:, year: Time.current.year, month: 1, distance: 80_000)

    get insights_path

    expect(insights_viewed_states).to eq(['with_data'])
  end

  it 'reports insufficient data when the user has points but no statistics for the period' do
    create(:point, user:)

    get insights_path

    expect(insights_viewed_states).to eq(['insufficient_data'])
  end

  it 'does not report a year switch as another opening' do
    create(:stat, user:, year: Time.current.year, month: 1, distance: 80_000)

    get insights_path(year: Time.current.year)

    expect(insights_viewed_states).to be_empty
  end

  it 'reports nothing for a user who has not allowed analytics' do
    user.update!(product_analytics_consent: nil)

    get insights_path

    expect(insights_viewed_states).to be_empty
  end

  it 'reports nothing on self-hosted instances' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

    get insights_path

    expect(insights_viewed_states).to be_empty
  end

  describe 'insights_viewed_after_import' do
    def after_import_upload_ids
      selector = '[data-controller="analytics-event"][data-analytics-event-name-value="insights_viewed_after_import"]'
      Nokogiri::HTML(response.body)
              .css(selector)
              .map { |signal| JSON.parse(signal['data-analytics-event-props-value'])['upload_id'] }
    end

    def seen_on_map(upload_id)
      AnalyticsEvent.record(user:, event: :first_map_data_viewed, upload_id:,
                            dedup_key: "first_map_data_viewed:upload:#{upload_id}")
    end

    it 'reports the first opening after an upload was seen on the map, once' do
      seen_on_map(41)

      get insights_path
      expect(after_import_upload_ids).to eq([Analytics::Upload.token(41)])
      expect(AnalyticsEvent.event_insights_viewed_after_import.sole).to have_attributes(user_id: user.id, upload_id: 41)

      get insights_path
      expect(after_import_upload_ids).to be_empty
    end

    it 'does not count an opening before the upload was seen on the map' do
      get insights_path

      expect(after_import_upload_ids).to be_empty
      expect(AnalyticsEvent.event_insights_viewed_after_import).to be_empty
    end

    it 'counts an opening of another year too' do
      seen_on_map(41)

      get insights_path(year: 2025)

      expect(after_import_upload_ids).to eq([Analytics::Upload.token(41)])
    end

    it 'does not count a hover prefetch of the page' do
      seen_on_map(41)

      get insights_path, headers: { 'X-Sec-Purpose' => 'prefetch' }

      expect(AnalyticsEvent.event_insights_viewed_after_import).to be_empty
    end

    it 'does not count the account-wide first map view from before uploads were tracked' do
      AnalyticsEvent.record(user:, event: :first_map_data_viewed, dedup_key: "first_map_data_viewed:#{user.id}")

      get insights_path

      expect(after_import_upload_ids).to be_empty
    end

    it 'reports nothing on self-hosted instances' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
      seen_on_map(41)

      get insights_path

      expect(after_import_upload_ids).to be_empty
      expect(AnalyticsEvent.event_insights_viewed_after_import).to be_empty
    end
  end
end
