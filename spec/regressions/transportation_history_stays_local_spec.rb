# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Transportation history stays local during reclassification' do
  let(:user) { create(:user) }
  let(:import) { create(:import, user:) }
  let(:track) { create(:track, user:, start_at: Time.zone.at(100), end_at: Time.zone.at(110)) }

  before do
    allow(DawarichSettings).to receive_messages(map_matching_enabled?: true, atlas_url: 'http://atlas:4567')
    [100, 110].each do |timestamp|
      create(:point, user:, track:, import:, timestamp:, longitude: 13.4 + (timestamp - 100) * 0.001, latitude: 52.5)
    end
    create(:track_segment, :anchored, track:, transportation_mode: :walking, corrected_at: Time.current,
                                      start_at: track.start_at, end_at: track.end_at)
    allow_any_instance_of(TransportationModes::Detector).to receive(:call).and_return([])
  end

  it 'leaves old tracks available for a bounded backfill after reclassification' do
    expect { TransportationModes::ReclassifyTrackJob.perform_now(track.id) }
      .not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.map_matching_status).to be_nil
  end

  it 'does not submit historical tracks when backfilling imported transportation modes' do
    expect { Tracks::Reprocessor.new(import:).reprocess_for_import }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.map_matching_status).to be_nil
  end

  it 'keeps a current match and clears a stale one without uploading the track' do
    digest = MapMatching::Fingerprint.call(MapMatching::Input.new(track))
    track.update_columns(map_matching_status: :matched, map_matching_input_digest: digest,
                         matched_path: 'MULTILINESTRING((13.4 52.5, 13.41 52.5))',
                         map_matching_data: { policy_version: MapMatching::QualityPolicy::VERSION })
    TransportationModes::ReclassifyTrackJob.perform_now(track.id)
    expect(track.reload).to be_map_matching_status_matched

    track.track_segments.first.update!(transportation_mode: :cycling)
    expect { TransportationModes::ReclassifyTrackJob.perform_now(track.id) }
      .not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.matched_path).to be_nil
    expect(track.map_matching_input_digest).to be_nil
    expect(track.map_matching_status).to be_nil
  end
end
