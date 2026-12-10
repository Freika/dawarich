# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Import analytics events', type: :request do
  let(:user) { create(:user, :analytics_consented) }
  let(:file) { fixture_file_upload('owntracks/2024-03.rec', 'text/plain') }
  let(:blob) do
    ActiveStorage::Blob.create_and_upload!(io: file.open, filename: file.original_filename,
                                           content_type: file.content_type)
  end
  let(:signed_id) { blob.signed_id }

  def signals(name)
    Nokogiri::HTML(response.body).css("[data-controller=\"analytics-event\"][data-analytics-event-name-value=\"#{name}\"]")
  end

  def import_started_signals = signals('import_started')

  def upload_failed_categories
    signals('import_upload_failed').map { |signal| JSON.parse(signal['data-analytics-event-props-value'])['category'] }
  end

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    sign_in user
  end

  it 'hands the next page a single import_started signal for an accepted import' do
    post imports_path, params: { import: { source: 'owntracks', files: [signed_id] } }
    follow_redirect!

    upload_id = user.imports.sole.id
    expect(import_started_signals.size).to eq(1)
    expect(JSON.parse(import_started_signals.first['data-analytics-event-props-value']))
      .to eq('files' => 1, 'upload_id' => Analytics::Upload.token(upload_id))

    get imports_path
    expect(import_started_signals).to be_empty
  end

  it 'stores when the upload was accepted, under the id its outcome uses' do
    post imports_path, params: { import: { source: 'owntracks', files: [signed_id] } }

    started = AnalyticsEvent.event_import_started.sole
    expect(started).to have_attributes(user_id: user.id, upload_id: user.imports.sole.id)
    expect(started.created_at).to be_within(1.minute).of(Time.current)
  end

  it 'counts an upload of several files as one import_succeeded' do
    second_blob = ActiveStorage::Blob.create_and_upload!(
      io: File.open(Rails.root.join('spec/fixtures/files/owntracks/2023-02_old.rec')),
      filename: '2023-02_old.rec', content_type: 'text/plain'
    )
    post imports_path, params: { import: { source: 'owntracks', files: [signed_id, second_blob.signed_id] } }

    first, second = user.imports.order(:id).to_a
    [first, second].each do |import|
      import.update!(status: :completed)
      create(:point, user:, import:)
      Analytics::ImportOutcome.new(import).call
    end

    expect(AnalyticsEvent.event_import_succeeded.sole.properties).to include('result' => 'complete', 'files' => 2)
    succeeded = AnalyticsEvent.event_import_succeeded.sole
    expect(AnalyticsEvent.event_import_started.sole.upload_id).to eq(succeeded.upload_id)
  end

  it 'sends no import_started when no file was accepted' do
    post imports_path, params: { import: { source: 'owntracks', files: ['not-a-signed-id'] } }
    get imports_path

    expect(import_started_signals).to be_empty
    expect(AnalyticsEvent.event_import_started).to be_empty
  end

  describe 'import_upload_failed when the server rejects the upload' do
    it 'reports an upload without a valid file reference once' do
      post imports_path, params: { import: { source: 'owntracks', files: [file] } }
      expect(response).to have_http_status(:see_other)
      get new_import_path

      expect(upload_failed_categories).to eq(['invalid_file_reference'])

      get new_import_path
      expect(upload_failed_categories).to be_empty
    end

    it 'reports a submission without files' do
      post imports_path, params: { import: { source: 'owntracks', files: [''] } }
      expect(response).to have_http_status(:see_other)
      get new_import_path

      expect(upload_failed_categories).to eq(['no_files'])
    end

    it 'reports the points limit' do
      stub_const('DawarichSettings::BASIC_PAID_PLAN_LIMIT', 10)
      user.update_column(:points_count, 10)

      post imports_path, params: { import: { source: 'owntracks', files: [signed_id] } }
      expect(response).to have_http_status(:see_other)
      get imports_path

      expect(upload_failed_categories).to eq(['points_limit'])
    end

    it 'reports an unexpected server error with its category only' do
      post imports_path, params: { import: { source: 'owntracks', files: ['not-a-signed-id'] } }
      expect(response).to have_http_status(:see_other)
      get new_import_path

      props = signals('import_upload_failed').map { |signal| JSON.parse(signal['data-analytics-event-props-value']) }
      expect(props).to eq([{ 'category' => 'server_error' }])
    end

    it 'does not report the points limit check when the import page is only opened' do
      stub_const('DawarichSettings::BASIC_PAID_PLAN_LIMIT', 10)
      user.update_column(:points_count, 10)

      get new_import_path
      get imports_path

      expect(upload_failed_categories).to be_empty
    end
  end

  it 'records and signals nothing for a user who has not allowed analytics' do
    user.update!(product_analytics_consent: false)

    post imports_path, params: { import: { source: 'owntracks', files: [signed_id] } }
    follow_redirect!
    post imports_path, params: { import: { source: 'owntracks', files: [''] } }
    get new_import_path

    expect(signals('import_started') + signals('import_upload_failed')).to be_empty
    expect(AnalyticsEvent.count).to eq(0)
    expect(response.body).to include('data-upload-analytics-value="false"')
  end

  it 'sends no signal on self-hosted instances' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

    post imports_path, params: { import: { source: 'owntracks', files: [signed_id] } }
    follow_redirect!

    expect(import_started_signals).to be_empty
    expect(AnalyticsEvent.count).to eq(0)
  end
end
