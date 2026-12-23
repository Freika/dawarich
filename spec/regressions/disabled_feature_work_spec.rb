# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Background work for disabled features' do
  let(:user) do
    create(:user, settings: { 'family_enabled' => false, 'achievements_enabled' => 'false',
                              'trip_detection_enabled' => '0' })
  end

  it 'skips both bulk checks before creating per-user jobs' do
    create(:point, user:)
    create(:home, user:, place: create(:place, user:))
    clear_enqueued_jobs

    Achievements::BulkCheckJob.perform_now
    Trips::BulkDetectJob.perform_now
    expect(Achievements::CheckJob).not_to have_been_enqueued
    expect(Trips::DetectJob).not_to have_been_enqueued
  end

  it 'does not schedule, debounce or remember disabled work' do
    clear_achievement_checks(user.id)
    clear_trip_detection_schedule(user.id)
    clear_enqueued_jobs
    expect { |probe| Achievements::CheckJob.schedule(user.id, &probe) }.not_to yield_control
    Achievements::CheckJob.schedule(user.id, oldest_timestamp: 10)
    Achievements::CheckJob.defer(user.id, oldest_timestamp: 20)
    Trips::DetectJob.schedule(user.id)

    expect(Achievements::CheckJob.pending_timestamps(user.id)).to be_empty
    expect(Achievements::CheckJob).not_to have_been_enqueued
    expect(Trips::DetectJob).not_to have_been_enqueued
  end

  it 'rechecks progress if achievements are enabled between import deletion batches' do
    import = create(:import, user:)
    2.times { |i| create(:point, user:, import:, timestamp: 1.year.ago.to_i + i) }
    stub_const('Imports::Destroy::BATCH_SIZE', 1)
    allow(Points::TileEpoch).to receive(:bump).and_wrap_original do |original, *args, **kwargs|
      original.call(*args, **kwargs)
      if import.points.count == 1
        User.find(user.id).update_column(:settings, user.settings.merge('achievements_enabled' => true))
        clear_achievement_checks(user.id)
      end
    end

    expect { Imports::Destroy.new(user, import).call }.to have_enqueued_job(Achievements::CheckJob).with(user.id)
    expect(Achievements::CheckJob.pending_timestamps(user.id)).to eq([0])
  end

  it 'skips dirty states before checking geography, privacy or selections' do
    Achievements::CollectionState.for_user!(user.id)
    allow(Achievements::CollectionState).to receive(:for_user!).and_call_original
    allow(Achievements::PrivacyFingerprint).to receive(:call).and_call_original
    Achievements::RefreshCollectionsJob.perform_now
    Achievements::CollectionSchedule.call(user, throttle: false)
    Achievements::CollectionChecker.new(user).call

    expect(Achievements::CollectionState).not_to have_received(:for_user!)
    expect(Achievements::PrivacyFingerprint).not_to have_received(:call)
  end

  it 'releases pending claims when queued work finds the feature switched off' do
    state = Achievements::CollectionState.for_user!(user.id)
    state.update!(requested_at: Time.current)
    exploration = Exploration::State.create!(user_id: user.id, activated_at: Time.current, requested_at: Time.current)
    expect(Achievements::CollectionChecker).not_to receive(:new)
    expect(Exploration::Rebuild).not_to receive(:new)

    Achievements::CollectionCheckJob.perform_now(user.id)
    Exploration::RebuildJob.perform_now(user.id)
    expect(state.reload.requested_at).to be_nil
    expect(exploration.reload.requested_at).to be_nil
  end

  it 'keeps automatic hexagon refreshes when the independent fog layer is enabled' do
    user.update!(settings: user.settings.merge('enabled_map_layers' => ['Fog of War']))
    Exploration::State.create!(user_id: user.id, activated_at: Time.current, revision: 1)
    expect { Exploration::RefreshJob.perform_now }.to have_enqueued_job(Exploration::RebuildJob).with(user.id)
  end

  it 'avoids loading the family and membership for disabled viewers' do
    expect(user).not_to receive(:family)
    expect(user).not_to receive(:in_family?)
    expect(user.family_map_sharing_active?).to be(false)
    expect(SharedLink.family_trips_for(user)).to be_empty
  end

  it 'skips automatic exploration refreshes after achievements are disabled but still serves explicit fog requests' do
    Exploration::State.create!(user_id: user.id, activated_at: Time.current, revision: 1)
    expect { Exploration::RefreshJob.perform_now }.not_to have_enqueued_job(Exploration::RebuildJob)
    expect { Exploration::Schedule.call(user) }
      .to have_enqueued_job(Exploration::RebuildJob).with(user.id, on_demand: true)
    rebuild = instance_double(Exploration::Rebuild, call: nil)
    allow(Exploration::Rebuild).to receive(:new).with(user).and_return(rebuild)
    Exploration::RebuildJob.perform_now(user.id, on_demand: true)
    expect(rebuild).to have_received(:call)
  end
end
