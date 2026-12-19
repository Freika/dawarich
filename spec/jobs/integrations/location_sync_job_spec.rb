# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Integrations::LocationSyncJob, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  let(:service) { 'owntracks_recorder' }
  let(:url) { 'https://recorder.test' }
  let(:settings) do
    { 'owntracks_recorder_url' => url, 'owntracks_recorder_username' => 'alex',
      'owntracks_recorder_device' => 'phone', 'owntracks_recorder_enabled' => true }
  end
  let(:user) { create(:user, settings:) }
  let(:point) { { '_type' => 'location', 'tst' => 1.minute.ago.to_i, 'lat' => 51.1, 'lon' => 12.3, 'vel' => 36 } }
  let(:source) { { user: 'alex', device: 'phone' } }

  def locations(rows, query = {})
    stub_request(:get, "#{url}/api/0/locations").with(query: hash_including(source.merge(query).stringify_keys))
                                                .to_return(body: { data: rows, status: 200 }.to_json)
  end

  it 'schedules enabled accounts and ignores disabled or missing users at execution' do
    user
    disabled = create(:user, settings: settings.merge('owntracks_recorder_enabled' => false))
    expect { Integrations::LocationSyncSchedulingJob.perform_now }
      .to have_enqueued_job(described_class).with(user.id, service).once
    expect(described_class).not_to have_been_enqueued.with(disabled.id, service)
    described_class.perform_now(disabled.id, service)
    described_class.perform_now(-1, service)
    expect(WebMock).not_to have_requested(:get, /recorder.test/)
  end

  it 'imports valid fixes, converts speeds and advances from the last successful retrieval even on empty polls' do
    travel_to(Time.utc(2026, 2, 1, 0, 10)) do
      invalid = [point.merge('_type' => 'waypoint'), point.merge('lat' => 99), point.except('tst'), nil]
      locations([point, point, *invalid], from: '2026-01-31T23:59:59', to: '2026-02-01T00:10:00')
      expect { described_class.perform_now(user.id, service) }.to change { user.points.count }.by(1)
      expect(user.reload.points_count).to eq(1)
      expect(user.points.first.velocity.to_f).to eq(10)
      expect(user.points.first.topic).to eq('owntracks/alex/phone')
      expect(user.settings['owntracks_recorder_last_synced_at']).to eq('2026-02-01T00:10:00Z')
    end
    travel_to(Time.utc(2026, 2, 1, 0, 20)) do
      locations([], from: '2026-02-01T00:09:59', to: '2026-02-01T00:20:00')
      described_class.perform_now(user.id, service)
      expect(user.reload.settings['owntracks_recorder_sync_from']).to eq(Time.current.to_i)
    end
  end

  it 'runs history one month at a time, without live broadcasts or changing the automatic cursor' do
    user.update!(settings: settings.merge('owntracks_recorder_history_id' => 'run', 'owntracks_recorder_sync_from' => 8,
                                          'owntracks_recorder_enabled' => false))
    paths = %w[rec/alex/phone/2024-02.rec 2024-01.rec 2024-02.rec]
    stub_request(:get, "#{url}/api/0/list").with(query: source).to_return(body: { results: paths }.to_json)
    jan = point.merge('tst' => Time.utc(2024, 1, 1).to_i)
    locations([jan], from: '2023-12-31T23:59:59', to: '2024-02-01T00:00:00')
    locations([jan, point], from: '2024-01-31T23:59:59', to: '2024-03-01T00:00:00')
    expect(Points::LiveBroadcaster).not_to receive(:new)
    expect { described_class.perform_now(user.id, service, 'run') }
      .to have_enqueued_job(described_class).with(user.id, service, 'run', ['2024-02'])
      .and have_enqueued_job(Stats::CalculatingJob)
    described_class.perform_now(user.id, service, 'run', ['2024-02'])
    expect(user.points.count).to eq(2)
    expect(user.reload.settings).to include('owntracks_recorder_history_status' => 'ok',
                                            'owntracks_recorder_sync_from' => 8, 'owntracks_recorder_history_id' => nil)
    described_class.perform_now(user.id, service, 'run', ['2024-02'])
    expect(WebMock).to have_requested(:get, %r{/locations}).twice
  end

  it 'leaves a failed window retryable, with no error details in settings' do
    user.update!(settings: settings.merge('owntracks_recorder_sync_from' => 123))
    stub_request(:get, %r{/locations}).to_return(status: 401, body: 'private details')
    expect do
      described_class.perform_now(user.id, service)
    end.to have_enqueued_job(described_class).with(user.id, service)
    job = described_class.new(user.id, service)
    job.exception_executions = { '[StandardError]' => 2 }
    job.perform_now
    expect(user.reload.settings).to include('owntracks_recorder_sync_status' => 'failed',
                                            'owntracks_recorder_sync_from' => 123)
    expect(user.settings.to_s).not_to include('private details')
  end

  it 'does not overwrite a changed source or unrelated preferences' do
    sync = Integrations::LocationSync.new(user, 'owntracks_recorder')
    user.update!(settings: settings.merge('owntracks_recorder_device' => 'new', 'route_opacity' => 0.9))
    locations([point])
    expect { sync.recent }.not_to(change { user.points.count })
    expect(user.reload.settings).to include('route_opacity' => 0.9, 'owntracks_recorder_device' => 'new')
    expect(user.settings['owntracks_recorder_sync_from']).to be_nil
  end

  it 'observes the cloud point limit within a batch and keeps the cursor for a later retry' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    stub_const('DawarichSettings::BASIC_PAID_PLAN_LIMIT', 1)
    account = create(:user, settings:, plan: :pro, skip_auto_trial: true)
    locations([point, point.merge('tst' => 2.minutes.ago.to_i)])
    described_class.perform_now(account.id, service)
    expect(account.points.count).to eq(1)
    expect(account.reload.settings['owntracks_recorder_sync_status']).to eq('limit')
    expect(account.settings['owntracks_recorder_sync_from']).to be_nil
  end

  it 'discards a superseded history job and records an error only on the current run' do
    described_class.start_history(user, service)
    first_id = user.reload.settings['owntracks_recorder_history_id']
    described_class.start_history(user, service)
    current_id = user.reload.settings['owntracks_recorder_history_id']
    described_class.perform_now(user.id, service, first_id)
    expect(WebMock).not_to have_requested(:get, %r{/list})
    stub_request(:get, %r{/list}).to_return(body: 'invalid')
    job = described_class.new(user.id, service, current_id)
    job.exception_executions = { '[StandardError]' => 2 }
    job.perform_now
    expect(user.reload.settings).to include('owntracks_recorder_history_status' => 'failed',
                                            'owntracks_recorder_history_id' => nil)
  end

  it 'reschedules manual history if an automatic run already holds the account lock' do
    allow(ActiveRecord::Base).to receive(:with_advisory_lock).and_return(false)
    expect { described_class.perform_now(user.id, service, 'run', ['2024-01']) }
      .to have_enqueued_job(described_class).with(user.id, service, 'run', ['2024-01'])
  end

  it 'does not import for cloud accounts without integration access' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    described_class.perform_now(create(:user, :lite_plan, settings:, skip_auto_trial: true).id, service)
    expect(WebMock).not_to have_requested(:get, /recorder.test/)
  end

  it 'skips inactive accounts' do
    described_class.perform_now(create(:user, :inactive, settings:, skip_auto_trial: true).id, service)
    expect(WebMock).not_to have_requested(:get, /recorder.test/)
  end
end
