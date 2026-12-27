# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Matching live and historical routes' do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }

  before do
    allow(DawarichSettings).to receive_messages(map_matching_enabled?: true, atlas_url: 'http://atlas:4567')
  end

  def walk(start_time)
    trip = TransportationTraceGenerator.trip(
      legs: [{ mode: :walking, duration_s: 300, dt_s: 5 }], start_time:, seed: 11
    )
    trip[:points].map do |point|
      { timestamp: point[:timestamp], lonlat: "POINT(#{point[:lon]} #{point[:lat]})",
        accuracy: point[:accuracy], velocity: point[:velocity].to_s }
    end
  end

  def old_walk(year)
    start_time = Time.zone.local(year, 1, 15, 12)
    track = create(:track, user:, start_at: start_time, end_at: start_time + 5.minutes)
    Point.insert_all(walk(start_time).map { |point| point.merge(user_id: user.id, track_id: track.id) })
    track
  end

  [nil, 2024].each do |year|
    it "keeps #{year || 'all years'} local during chunk generation and boundary resolution" do
      original_ids = [old_walk(2023).id, old_walk(2024).id]

      expect do
        perform_enqueued_jobs(only: [Tracks::TimeChunkProcessorJob, Tracks::BoundaryResolverJob]) do
          Users::RecalculateDataJob.perform_now(user.id, year:, only: 'tracks', notify: false,
                                                        anomaly_rebuild: year.present?)
        end
      end.not_to have_enqueued_job(Tracks::MapMatchJob)

      expect(user.tracks.count).to eq(2)
      expect(user.tracks.ids & original_ids).to eq(year ? [original_ids.first] : [])
      expect(user.tracks.pluck(:map_matching_status)).to all(be_nil)
      expect do
        Tracks::MapMatchingBackfillJob.perform_now(user.id, MapMatching::Provider.destination, 1)
      end.to have_enqueued_job(Tracks::MapMatchJob).once
    end
  end

  it 'does not upload a historical track when its points are rechecked' do
    track = old_walk(2024)
    create(:track_segment, :anchored, track:, transportation_mode: :walking,
                                      start_at: track.start_at, end_at: track.end_at)
    expect { Tracks::RecalculateJob.perform_now(track.id) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.map_matching_status).to be_nil
  end

  it 'does not grant a matching arrival to a public link created during the debounce' do
    start = 10.minutes.ago
    track = create(:track, user:, start_at: start, end_at: start + 5.minutes,
                           original_path: 'LINESTRING(13.4 52.5, 13.41 52.51)')
    create(:point, user:, track:, timestamp: start.to_i, longitude: 13.4, latitude: 52.5)
    create(:point, user:, track:, timestamp: track.end_at.to_i, longitude: 13.41, latitude: 52.51)
    late = { timestamp: start.to_i + 150, lonlat: 'POINT(13.405 52.505)' }
    rows = Points::Intake.call(user_id: user.id, payloads: [late])
    create(:shared_link, user:, resource_type: :track, resource_id: track.id)

    Tracks::RealtimeGenerationJob.perform_now(user.id)

    expect(track.reload.points.count).to eq(2)
    expect(user.points.find(rows.first.fetch('id')).track_id).to be_nil
  end

  it 'matches fresh API points without a shared link, ignoring older arrivals and duplicate submissions' do
    recent = walk(6.minutes.ago)
    Points::Intake.call(user_id: user.id, payloads: recent + walk(2.days.ago))
    expect { Tracks::RealtimeGenerationJob.perform_now(user.id) }.to have_enqueued_job(Tracks::MapMatchJob).once
    expect(user.tracks.sole).to be_map_matching_status_pending

    user.tracks.sole.update_columns(Track.empty_map_matching)
    Points::Intake.call(user_id: user.id, payloads: recent)
    expect { Tracks::RealtimeGenerationJob.perform_now(user.id) }.not_to have_enqueued_job(Tracks::MapMatchJob)
  end

  it 'leaves recently rebuilt or imported points local without live arrivals' do
    Points::Intake.call(user_id: user.id, payloads: walk(6.minutes.ago), mode: :bulk)
    expect { Tracks::RealtimeGenerationJob.perform_now(user.id, []) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(user.tracks.sole.map_matching_status).to be_nil
  end

  it 'keeps a continuous trip local when a sync splits bulk and live points without import IDs' do
    bulk, live = walk(17.minutes.ago).partition { |point| point[:timestamp] < 15.minutes.ago.to_i }
    Points::Intake.call(user_id: user.id, payloads: bulk, mode: :bulk)
    Points::Intake.call(user_id: user.id, payloads: live)
    expect { Tracks::RealtimeGenerationJob.perform_now(user.id) }.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(user.tracks.sole.points.count).to eq(bulk.size + live.size)
    expect(user.tracks.sole.map_matching_status).to be_nil
  end

  it 'releases the claim without sending if realtime evidence disappears before dispatch' do
    Points::Intake.call(user_id: user.id, payloads: walk(6.minutes.ago))
    Tracks::RealtimeGenerationJob.perform_now(user.id)
    expect(user.tracks.sole).to be_map_matching_status_pending
    Sidekiq.redis { |redis| redis.del("map_matching:live:#{user.id}") }

    expect(MapMatching::Processor).not_to receive(:new)
    perform_enqueued_jobs(only: Tracks::MapMatchJob)
    expect(user.tracks.sole.map_matching_status).to be_nil
    expect do
      Tracks::MapMatchingBackfillJob.perform_now(user.id, MapMatching::Provider.destination, 1)
    end.to have_enqueued_job(Tracks::MapMatchJob).once
  end

  it 'matches a live trip across successive batches until the live window closes' do
    first, last = walk(6.minutes.ago).partition { |point| point[:timestamp] < 4.minutes.ago.to_i }
    [first, last].each do |batch|
      Points::Intake.call(user_id: user.id, payloads: batch)
      expect { Tracks::RealtimeGenerationJob.perform_now(user.id) }.to have_enqueued_job(Tracks::MapMatchJob).once
    end
    expect(user.tracks.sole.points.count).to eq(first.size + last.size)
    expect(MapMatching::Processor).not_to receive(:new)
    travel 6.hours do
      perform_enqueued_jobs(only: Tracks::MapMatchJob)
      expect(user.tracks.sole.map_matching_status).to be_nil
    end
  end
end
