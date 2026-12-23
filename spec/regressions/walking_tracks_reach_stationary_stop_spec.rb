# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Walking tracks reach a stationary stop' do
  let(:start_timestamp) { Time.utc(2025, 2, 10, 9).to_i }
  let(:user) do
    create(:user, settings: {
             'timezone' => 'UTC',
      'minutes_between_routes' => 30,
      'visit_radius_meters' => 100,
      'visit_min_duration_minutes' => 5
           })
  end

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
  end

  it 'keeps the walking points on both sides of a 15-minute stop in generated map tracks' do
    # Made-up coordinates in the open South Pacific. Walk north at 1 m/s,
    # report every 30 seconds, stop for 15 minutes, then resume walking.
    approach = (0..20).map { |step| create_sample(step * 30, step * 30) }
    dwell = (1..30).map { |step| create_sample(600 + step * 30, 600) }
    departure = (1..20).map { |step| create_sample(1500 + step * 30, 600 + step * 30) }
    feed = approach + dwell + departure
    chunk = {
      chunk_id: 'synthetic-walking-stop',
      start_timestamp: start_timestamp,
      end_timestamp: feed.last.timestamp,
      buffer_start_timestamp: start_timestamp,
      buffer_end_timestamp: feed.last.timestamp
    }
    session = instance_double(Tracks::SessionManager, session_exists?: true,
                                                     increment_completed_chunks: true,
                                                     increment_tracks_created: true)
    allow(Tracks::SessionManager).to receive(:new).with(user.id, 'synthetic-walking-session').and_return(session)

    Tracks::TimeChunkProcessorJob.perform_now(user.id, 'synthetic-walking-session', chunk)

    expect(user.tracks.count).to be_positive
    walking_ids = (approach + departure).map(&:id)
    missing_offsets = user.points.where(id: walking_ids, track_id: nil).order(:timestamp)
                          .pluck(:timestamp).map { |timestamp| timestamp - start_timestamp }
    expect(missing_offsets).to eq([]),
                               "Walking points disappeared from map tracks at seconds #{missing_offsets.inspect}"
  end

  def create_sample(seconds, north_meters)
    create(:point, user: user, tracker_id: 'synthetic-walking-stop',
                   timestamp: start_timestamp + seconds,
                   lonlat: "POINT(-140.0 #{-45.0 + north_meters / 111_320.0})",
                   velocity: 1, accuracy: 5)
  end
end
