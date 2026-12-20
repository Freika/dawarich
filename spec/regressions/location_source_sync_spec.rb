# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Location source sync', type: :job do
  let(:service) { 'owntracks_recorder' }
  let(:settings) do
    { 'owntracks_recorder_url' => 'https://recorder.test', 'owntracks_recorder_username' => 'alex',
      'owntracks_recorder_device' => 'phone', 'owntracks_recorder_enabled' => true,
      'owntracks_recorder_history_id' => 'run' }
  end
  let(:user) { create(:user, settings:) }
  let(:fix) { { 'lat' => 51.1, 'lon' => 12.3, 'tst' => 2.days.ago.to_i, 'tid' => 'ph' } }

  def recorder(*rows)
    stub_request(:get, %r{recorder.test/api/0/locations}).to_return(body: { data: rows }.to_json)
  end

  it 'preserves an existing point and its original metadata on overlapping history imports' do
    recorder(fix)
    point = create(:point, user:, lonlat: 'POINT(12.3 51.1)', timestamp: fix['tst'], tracker_id: 'gps',
                           accuracy: 3, raw_data: { 'original' => true })
    original = point.reload.attributes
    month = Time.at(fix['tst']).utc.strftime('%Y-%m')
    Integrations::LocationSyncJob.perform_now(user.id, service, 'run', [month])
    expect(user.reload.settings['owntracks_recorder_history_status']).to eq('ok')
    expect(point.reload.attributes).to eq(original)
  end

  it 'restores processing at the account limit without broadcasting recent points twice' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    stub_const('DawarichSettings::BASIC_PAID_PLAN_LIMIT', 2)
    account = create(:user, settings:, plan: :pro, skip_auto_trial: true)
    recorder(fix, fix.merge('tst' => 1.minute.ago.to_i))
    attempts = 0
    allow(Stats::CalculatingJob).to receive(:perform_later).and_wrap_original do |original, *args|
      attempts += 1
      raise 'queue unavailable' if attempts == 1

      original.call(*args)
    end
    expect(Points::LiveBroadcaster).to receive(:new).once.and_call_original
    expect { Integrations::LocationSyncJob.perform_now(account.id, service) }
      .to have_enqueued_job(Integrations::LocationSyncJob)
    expect(account.points.count).to eq(2)
    expect { perform_enqueued_jobs(only: Integrations::LocationSyncJob) }.to have_enqueued_job(Stats::CalculatingJob)
    expect(account.reload.settings['owntracks_recorder_sync_status']).to eq('ok')
    expect(account.points.count).to eq(2)
  end

  it 'only sends the new position to live processing when a duplicate shares its timestamp' do
    timestamp = 1.minute.ago.to_i
    create(:point, user:, lonlat: 'POINT(12.3 51.1)', timestamp:)
    recorder(fix.merge('tst' => timestamp, 'lat' => 51.2, 'acc' => 4), fix.merge('tst' => timestamp, 'acc' => 600))
    allow(GeofenceEvents::Evaluator).to receive(:call)
    Integrations::LocationSyncJob.perform_now(user.id, service)
    expect(GeofenceEvents::Evaluator).to have_received(:call).with(
      user_id: user.id, rows: anything, payloads: [hash_including(accuracy: 4)]
    )
  end

  it 'does not advance live sharing or geofence state for a phone clock ahead of the poll' do
    recorder(fix.merge('tst' => 1.hour.from_now.to_i))
    expect(Points::LiveBroadcaster).not_to receive(:new)
    expect(GeofenceEvents::Evaluator).not_to receive(:call)
    expect { Integrations::LocationSyncJob.perform_now(user.id, service) }.to change { user.points.count }.by(1)
  end
end
