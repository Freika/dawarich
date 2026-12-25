# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::MapMatching::Enqueuer do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:from) { 15.minutes.ago.to_i }
  let(:track) do
    create(:track, user:, start_at: Time.zone.at(from), end_at: Time.zone.at(from + 10),
                   original_path: 'LINESTRING(13.4 52.5, 13.41 52.51)')
  end

  before do
    allow(DawarichSettings).to receive_messages(map_matching_enabled?: true, atlas_url: 'http://atlas:4567')
    create(:point, user:, track:, timestamp: from, longitude: 13.4, latitude: 52.5)
    create(:point, user:, track:, timestamp: from + 10, longitude: 13.41, latitude: 52.51)
    Tracks::MapMatching::LivePoints.record(user.id, track.points.ids)
    create(:track_segment, :anchored, track:, transportation_mode: :walking,
                                      start_at: Time.zone.at(from), end_at: Time.zone.at(from + 10))
  end

  def enqueue_live(route)
    described_class.call(route, arrivals: route.points.ids)
  end

  it 'requires a live arrival on this track or an explicit backfill' do
    other = create(:point, user:, timestamp: from + 20)
    expect do
      described_class.call(track)
      described_class.call(track, arrivals: [other.id])
    end.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.map_matching_status).to be_nil
  end

  it 'keeps a track local if any point falls outside the live window' do
    track.points.order(:timestamp).first.update_columns(timestamp: 7.hours.ago.to_i)
    expect { described_class.for_arrivals(user, track.points.ids) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.map_matching_status).to be_nil
  end

  it 'keeps a live arrival joined to an imported route local' do
    imported, live = track.points.order(:timestamp)
    imported.update_columns(import_id: create(:import, user:).id)
    expect { described_class.for_arrivals(user, [live.id]) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.map_matching_status).to be_nil
  end

  it 'claims a digest and enqueues exactly once for unchanged pending input' do
    expect { enqueue_live(track) }.to have_enqueued_job(Tracks::MapMatchJob).once

    digest = track.reload.map_matching_input_digest
    expect(track).to be_map_matching_status_pending

    expect { enqueue_live(track) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.map_matching_input_digest).to eq(digest)
  end

  it 're-enqueues unchanged input when the previous claim went stale' do
    enqueue_live(track)

    travel(2.hours) do
      expect { enqueue_live(track) }.to have_enqueued_job(Tracks::MapMatchJob).once
    end
  end

  it 'claims without changing the track revision the map editor checks' do
    expect { enqueue_live(track) }.not_to(change { track.reload.lock_version })
    expect(track).to be_map_matching_status_pending
  end

  it 'enqueues only after the surrounding transaction commits' do
    enqueued_inside_transaction = nil

    Track.transaction do
      enqueue_live(track)
      enqueued_inside_transaction = enqueued_jobs.count { |job| job[:job] == Tracks::MapMatchJob }
    end

    expect(enqueued_inside_transaction).to eq(0)
    expect(Tracks::MapMatchJob).to have_been_enqueued.once
  end

  it 'waits for recent points to settle and discards a superseded request' do
    freeze_time do
      track.update_columns(end_at: Time.current)
      expect { enqueue_live(track) }.to have_enqueued_job(Tracks::MapMatchJob).at(5.minutes.from_now)
      first = enqueued_jobs.last
      travel 45.seconds
      track.update_columns(end_at: Time.current)
      track.track_segments.first.update!(transportation_mode: :cycling)
      expect { enqueue_live(track) }.to have_enqueued_job(Tracks::MapMatchJob).at(5.minutes.from_now)
      expect(MapMatching::Processor).not_to receive(:new)
      ActiveJob::Base.execute(first)
      expect(track.reload).to be_map_matching_status_pending
    end
  end

  [ActiveJob::EnqueueError, RedisClient::CannotConnectError].each do |error|
    it "records #{error} from the adapter after the outer transaction commits" do
      allow(Tracks::MapMatchJob.queue_adapter).to receive(:enqueue).and_raise(error, 'queue unavailable')
      allow(ExceptionReporter).to receive(:call)
      Track.transaction do
        enqueue_live(track)
        expect(track.reload).to be_map_matching_status_pending
      end
      expect(track.reload).to be_map_matching_status_failed
      expect(track.map_matching_data.dig('error', 'code')).to eq('enqueue_failed')
    end
  end

  it 'does nothing when the global setting is off' do
    allow(DawarichSettings).to receive(:map_matching_enabled?).and_return(false)

    expect { enqueue_live(track) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.map_matching_status).to be_nil
  end

  it 'does not process demo tracks' do
    track.update!(demo: true)

    expect { enqueue_live(track) }.not_to have_enqueued_job(Tracks::MapMatchJob)
  end

  it 'counts a track with no eligible modes as skipped' do
    track.track_segments.update_all(transportation_mode: TrackSegment.transportation_modes[:train])

    expect { enqueue_live(track) }
      .to increment_yabeda_counter(Yabeda.dawarich_map_matching.tracks_total).with_tags(status: 'skipped')
  end

  it 'marks a track with no eligible modes as skipped without enqueueing' do
    track.track_segments.update_all(transportation_mode: TrackSegment.transportation_modes[:train])

    expect { enqueue_live(track) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload).to be_map_matching_status_skipped
    expect(track.matched_path).to be_nil
  end

  context 'with a matched result for the current input' do
    def publish_matched(policy_version:)
      digest = MapMatching::Fingerprint.call(MapMatching::Input.new(track))
      track.update_columns(
        matched_path: 'MULTILINESTRING((13.4 52.5, 13.41 52.51))',
        map_matching_status: Track.map_matching_statuses[:matched],
        map_matching_input_digest: digest,
        map_matching_data: { policy_version: }
      )
    end

    it 'invalidates mode edits while disabled without sending the track' do
      publish_matched(policy_version: MapMatching::QualityPolicy::VERSION)
      allow(DawarichSettings).to receive(:map_matching_enabled?).and_return(false)
      enqueue_live(track)
      expect(track.reload).to be_map_matching_status_matched

      track.track_segments.update_all(transportation_mode: TrackSegment.transportation_modes[:cycling])
      expect { enqueue_live(track) }.not_to have_enqueued_job(Tracks::MapMatchJob)
      expect(track.reload.matched_path).to be_nil
      expect(track.map_matching_input_digest).to be_nil
    end

    it 'leaves a result from the current policy alone' do
      publish_matched(policy_version: MapMatching::QualityPolicy::VERSION)

      expect { enqueue_live(track) }.not_to have_enqueued_job(Tracks::MapMatchJob)
      expect(track.reload).to be_map_matching_status_matched
    end

    it 're-enqueues a result produced by an older policy version' do
      publish_matched(policy_version: MapMatching::QualityPolicy::VERSION - 1)

      expect { enqueue_live(track) }.to have_enqueued_job(Tracks::MapMatchJob).once
      expect(track.reload).to be_map_matching_status_pending
    end
  end

  it 're-enqueues when a segment mode changes' do
    enqueue_live(track)
    first_digest = track.reload.map_matching_input_digest
    track.track_segments.first.update!(transportation_mode: :cycling)

    expect { enqueue_live(track) }.to have_enqueued_job(Tracks::MapMatchJob).once
    expect(track.reload.map_matching_input_digest).not_to eq(first_digest)
  end

  it 'preserves the new record marker used for boundary merging' do
    expect(track).to be_previously_new_record
    enqueue_live(track)
    expect(track).to be_previously_new_record
  end

  it 'cannot replace a newer claim with stale cached segments' do
    track.track_segments.load
    current = Track.find(track.id)
    current.track_segments.update_all(transportation_mode: TrackSegment.transportation_modes[:cycling])
    enqueue_live(current)
    digest = current.reload.map_matching_input_digest
    expect { enqueue_live(track) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.map_matching_input_digest).to eq(digest)
  end

  it 'limits shadow processing to sample members independently of preview access' do
    Flipper.enable(:map_matching_shadow_mode)
    Flipper.enable_actor(:map_matching_preview, user)
    expect { enqueue_live(track) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    Flipper.enable_actor(:map_matching_sample, user)
    expect { enqueue_live(track) }.to have_enqueued_job(Tracks::MapMatchJob)
  end
end
