# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Google phone import transportation modes' do
  let(:user) { create(:user) }
  let(:import) { create(:import, user:, source: :google_phone_takeout) }
  let(:start_time) { '2024-01-15T00:10:00Z' }
  let(:end_time) { '2024-01-15T00:13:00Z' }
  let(:candidate) { { type: 'WALKING', probability: 0.9 } }
  let(:activity) do
    { start: { latLng: '20.0°,20.030°' }, end: { latLng: '20.0°,20.039°' },
      distanceMeters: 1000, topCandidate: candidate }
  end
  let(:entry) { { startTime: start_time, endTime: end_time, activity: } }
  let(:data) { { semanticSegments: [entry] } }

  def import_file
    import.file.attach(io: StringIO.new(data.to_json), filename: 'Timeline.json', content_type: 'application/json')
    Imports::Create.new(user, import).call
    expect(import.reload).to be_completed
    expect(import).to be_additional_data_extraction_pending
  end

  def extract
    EnhancedImport::ExtractJob.perform_now(import.id)
    expect(import.reload).to be_additional_data_extraction_completed
  end

  def expect_walking
    expect(import.extraction_counts).to include(tracks: 1, segments: 1)
    track = user.tracks.sole
    expect(track.dominant_mode).to eq('walking')
    expect(track.track_segments.sole).to have_attributes(
      transportation_mode: 'walking', source: 'google_phone_takeout', confidence: 'high'
    )
  end

  [true, false].each do |trust_source|
    it "keeps historical Google routes local on import and re-extraction with trust_source=#{trust_source}" do
      allow(DawarichSettings).to receive_messages(map_matching_enabled?: true, atlas_url: 'http://atlas:4567')
      import_file
      expect { extract }.not_to have_enqueued_job(Tracks::MapMatchJob)
      expect_walking
      EnhancedImport::Destroy.new(import).call
      expect(user.tracks).to be_empty
      expect(user.points.count).to eq(2)

      import.claim_additional_data_extraction!('options' => { 'trust_source' => trust_source },
                                               'started_at' => Time.current.iso8601)
      expect { extract }.not_to have_enqueued_job(Tracks::MapMatchJob)
      expect(user.tracks.reload.sole.map_matching_status).to be_nil
    end
  end

  it 'gives Google first claim on the points before starting bulk generation' do
    expect { import_file }.not_to have_enqueued_job(Tracks::ParallelGeneratorJob)
    extract
    expect_walking
  end

  def process_chunk
    first, last = import.points.pick('MIN(timestamp), MAX(timestamp)')
    session = Tracks::SessionManager.new(user.id).create_session
    chunk = { buffer_start_timestamp: first, buffer_end_timestamp: last,
              start_timestamp: first, end_timestamp: last, untracked_only: true }
    Tracks::TimeChunkProcessorJob.perform_now(user.id, session.session_id, chunk)
    expect(session.get_session_data['completed_chunks']).to eq(1)
  ensure
    session&.cleanup_session
  end

  it 'reserves pending points even when another import starts a chunk in the same window' do
    import_file
    process_chunk
    expect(import.points.where.not(track_id: nil)).not_to exist
    extract
    expect_walking
  end

  it 'lets a full rebuild recover points after automatic extraction stalls' do
    import_file
    import.update!(additional_data_extraction_status: :running,
                   additional_data_extraction: import.additional_data_extraction.merge(
                     'started_at' => (Import::EXTRACTION_STALE_AFTER.ago - 1.minute).iso8601
                   ))
    expect(import).to be_extraction_stalled

    perform_enqueued_jobs(only: Tracks::TimeChunkProcessorJob) do
      Tracks::ParallelGenerator.new(user, mode: :bulk).call
    end

    expect(import.points.where(track_id: nil)).not_to exist
    expect(user.tracks.reload.sole.points.count).to eq(2)
  end

  it 'keeps points available to rebuilds during a manual extraction without a follow-up job' do
    import_file
    import.update!(additional_data_extraction: { 'options' => { 'trust_source' => true } })
    process_chunk
    expect(import.points.where(track_id: nil)).not_to exist
  end

  it 'waits through lock retries and schedules fallback generation on terminal failure' do
    import_file
    allow(Tracks::PerUserLock).to receive(:with_user_lock).and_raise(Tracks::PerUserLock::AcquisitionTimeout)
    expect { EnhancedImport::ExtractJob.perform_now(import.id) }.not_to have_enqueued_job(Tracks::ParallelGeneratorJob)
    expect(import.reload).to be_additional_data_extraction_pending
    expect do
      EnhancedImport::ExtractJob.perform_now(import.id, attempt: EnhancedImport::ExtractJob::MAX_LOCK_ATTEMPTS)
    end.to have_enqueued_job(Tracks::ParallelGeneratorJob)
    expect(import.reload).to be_additional_data_extraction_failed
  end

  it 'preserves corrections on a previously extracted track' do
    import_file
    extract
    segment = user.tracks.sole.track_segments.sole
    segment.update!(transportation_mode: :cycling, corrected_at: Time.current, source: 'user')
    expect { extract }.not_to have_enqueued_job(Tracks::ParallelGeneratorJob)
    expect(segment.reload.transportation_mode).to eq('cycling')
  end

  context 'with a top-level array' do
    let(:activity) do
      { start: 'geo:20.0,20.030', end: 'geo:20.0,20.039', distanceMeters: '1000', topCandidate: candidate }
    end
    let(:data) do
      [
        { startTime: '2024-01-15T00:00:00Z', endTime: start_time,
          visit: { topCandidate: { placeLocation: 'geo:20.0,20.030' } } },
        entry,
        { startTime: end_time, endTime: '2024-01-15T01:00:00Z',
          timelinePath: [{ point: 'geo:20.0,20.04', durationMinutesOffsetFromStartTime: '2' },
                         { point: 'geo:20.0,20.05', durationMinutesOffsetFromStartTime: '3' }] }
      ]
    end

    context 'with a malformed activity candidate' do
      let(:candidate) { 'unknown' }

      it 'imports the positions and leaves classification to the detector' do
        import_file
        expect { extract }.to have_enqueued_job(Tracks::ParallelGeneratorJob)
        expect(import.points.count).to eq(5)
        expect(import.extraction_counts).to include(visits: 1, places: 1)
        expect(import.extraction_counts[:tracks].to_i).to eq(0)
        process_chunk
        expect(user.tracks).to exist
      end
    end

    context 'with a lowercase activity name' do
      let(:candidate) { { type: 'in passenger vehicle', probability: '0.95' } }

      it 'uses the same mode for the endpoints and track' do
        import_file
        extract
        track = user.tracks.sole
        expect(track.dominant_mode).to eq('driving')
        expect(track.points.map { |point| point.motion_data['activity_type'] }).to eq(%w[driving driving])
      end
    end

    it 'keeps the activity label and schedules the remaining points after extraction' do
      import_file
      expect { extract }.to have_enqueued_job(Tracks::ParallelGeneratorJob).with(
        user.id, start_at: anything, end_at: anything, mode: :bulk, untracked_only: true
      )
      expect_walking
      expect(user.tracks.sole.track_segments.sole).to have_attributes(distance: 1000, duration: 180)
      expect(import.points.where(track_id: nil).count).to eq(3)
      expect(user.tracks.sole.points.map { |point| point.motion_data['activity_type'] }).to eq(%w[walking walking])
    end
  end

  context 'when generation already claimed the points' do
    let(:track) do
      create(:track, user:, start_at: start_time, end_at: end_time, dominant_mode: :driving,
                     distance: 900, duration: 180)
    end
    let(:segment) { create(:track_segment, track:, start_index: 0, end_index: 1, transportation_mode: :driving) }

    before do
      import_file
      import.points.update_all(track_id: track.id)
      segment
    end

    it 'keeps adoption, reclassification and undo local with matching enabled' do
      allow(DawarichSettings).to receive_messages(map_matching_enabled?: true, atlas_url: 'http://atlas:4567')
      expect { extract }.not_to have_enqueued_job(Tracks::MapMatchJob)
      expect_walking
      expect { EnhancedImport::Destroy.new(import).call }.not_to have_enqueued_job(Tracks::MapMatchJob)
      expect(track.reload.map_matching_status).to be_nil

      extract
      import.update!(additional_data_extraction: { 'options' => { 'trust_source' => false } })
      expect { extract }.not_to have_enqueued_job(Tracks::MapMatchJob)
      expect(track.reload.map_matching_status).to be_nil
    end

    it 'replaces an inferred mode without duplicating or taking ownership of the track' do
      extract
      expect_walking
      expect(track.reload.import_id).to be_nil
      expect(track.points.count).to eq(2)
    end

    it 'keeps the generated distance and duration in the timeline and digest' do
      extract
      days = Timeline::DayAssembler.new(user, start_at: start_time, end_at: end_time,
                                              privacy_zone_masker: Maps::PrivacyZoneMasker.none).call
      breakdown = Users::Digests::ActivityBreakdownCalculator.new(user, 2024, 1).call

      expect(days.sole.dig(:summary, :mode_distances)).to eq('walking' => 0.9)
      expect(breakdown.dig('walking', 'duration')).to eq(180)
      expect(track.track_segments.sole).to have_attributes(
        start_at: track.start_at, end_at: track.end_at, path: track.original_path
      )
    end

    it 'can re-extract the same annotation or switch back to detection' do
      extract
      extract
      expect_walking
      import.update!(additional_data_extraction: { 'options' => { 'trust_source' => false } })
      extract
      expect(track.track_segments.reload).not_to be_empty
      expect(track.track_segments.pluck(:source)).not_to include('google_phone_takeout')
    end

    it 'returns generated tracks to detection when extracted data is removed' do
      extract
      expect_walking
      EnhancedImport::Destroy.new(import).call
      expect(track.reload.points.count).to eq(2)
      expect(track.track_segments).not_to be_empty
      expect(track.track_segments.pluck(:source)).not_to include('google_phone_takeout')
    end

    it 'rolls back replacement when writing the source segment fails' do
      allow_any_instance_of(EnhancedImport::Writers::SegmentWriter).to receive(:upsert).and_raise('write failed')
      allow(ExceptionReporter).to receive(:call)
      expect { extract }.to raise_error('write failed')
      expect(track.track_segments.reload.sole).to eq(segment)
    end

    it 'preserves manual corrections' do
      segment.update!(corrected_at: Time.current)
      extract
      expect(track.track_segments.reload.sole).to eq(segment)
      expect(track.reload.dominant_mode).to eq('driving')
    end

    it 'does not relabel a longer journey for a partial overlap' do
      create(:point, user:, import:, track:, timestamp: Time.zone.parse(end_time).to_i + 60)
      extract
      expect(track.track_segments.reload.sole).to eq(segment)
    end

    it 'leaves detection in place when the user does not trust Google' do
      import.update!(additional_data_extraction: { 'options' => { 'trust_source' => false } })
      extract
      expect(track.track_segments.reload.sole).to eq(segment)
    end
  end
end
