# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Import deletion cleans up tracks left without points' do
  let(:user) { create(:user) }

  def point_on(import:, track:, offset:)
    create(:point, user: user, import: import, track: track,
                   timestamp: 1.hour.ago.to_i + offset)
  end

  it 'destroys a track whose only points belonged to the deleted import' do
    import = create(:import, user: user)
    track = create(:track, user: user)
    3.times { |i| point_on(import: import, track: track, offset: i * 60) }

    Imports::Destroy.new(user, import).call

    expect(Track.exists?(track.id)).to be(false)
  end

  it 'removes the orphaned track_segments along with the track' do
    import = create(:import, user: user)
    track = create(:track, user: user)
    create(:track_segment, track: track)
    point_on(import: import, track: track, offset: 0)

    Imports::Destroy.new(user, import).call

    expect(TrackSegment.where(track_id: track.id)).to be_empty
  end

  it 'keeps a track that still has points from another import' do
    deleted_import = create(:import, user: user)
    kept_import = create(:import, user: user)
    shared_track = create(:track, user: user)

    point_on(import: deleted_import, track: shared_track, offset: 0)
    point_on(import: kept_import, track: shared_track, offset: 60)

    Imports::Destroy.new(user, deleted_import).call

    expect(Track.exists?(shared_track.id)).to be(true)
    expect(shared_track.reload.points.count).to eq(1)
  end

  it 'releases the sole surviving point after the refresh runs' do
    import = create(:import, user:)
    track = create(:track, user:)
    point_on(import:, track:, offset: 0)
    survivor = point_on(import: nil, track:, offset: 60)

    perform_enqueued_jobs(only: Tracks::RecalculateJob) { Imports::Destroy.new(user, import).call }

    expect(Track.exists?(track.id)).to be(false)
    expect(survivor.reload.track_id).to be_nil
  end

  it 'rebuilds the remaining line once, leaving unrelated tracks alone' do
    import = create(:import, user:)
    track = create(:track, user:)
    create(:track, user:)
    2.times { |i| point_on(import:, track:, offset: i * 60) }
    3.times { |i| point_on(import: nil, track:, offset: 120 + (i * 60)) }

    expect { Imports::Destroy.new(user, import).call }
      .to have_enqueued_job(Tracks::RecalculateJob).with(track.id).once
    perform_enqueued_jobs(only: Tracks::RecalculateJob)
    expect(track.reload.original_path.num_points).to eq(3)
    expect([track.start_at.to_i, track.end_at.to_i]).to eq(track.points.order(:timestamp).pluck(:timestamp).minmax)
  end

  it 'keeps remaining points local during import deletion' do
    allow(DawarichSettings).to receive_messages(map_matching_enabled?: true, atlas_url: 'http://atlas:4567')
    import = create(:import, user:)
    track = create(:track, user:)
    point_on(import:, track:, offset: 0)
    first = point_on(import: nil, track:, offset: 60)
    last = point_on(import: nil, track:, offset: 120)
    create(:track_segment, :anchored, track:, transportation_mode: :walking,
                                      start_at: Time.zone.at(first.timestamp), end_at: Time.zone.at(last.timestamp))

    expect do
      perform_enqueued_jobs(only: Tracks::RecalculateJob) { Imports::Destroy.new(user, import).call }
    end.not_to have_enqueued_job(Tracks::MapMatchJob)
    expect(track.reload.original_path.num_points).to eq(2)
    expect(track.map_matching_status).to be_nil
  end

  it 'resumes after the queue fails with no import points left' do
    import = create(:import, user:)
    track = create(:track, user:)
    point_on(import:, track:, offset: 0)
    2.times { |i| point_on(import: nil, track:, offset: (i + 1) * 60) }
    allow(ActiveJob).to receive(:perform_all_later).and_raise('queue unavailable')
    expect { Imports::Destroy.new(user, import).call }.to raise_error('queue unavailable')
    expect(import.points.count).to eq(0)
    allow(ActiveJob).to receive(:perform_all_later).and_call_original

    perform_enqueued_jobs(only: Tracks::RecalculateJob) { Imports::Destroy.new(user, import.reload).call }
    expect(track.reload.original_path.num_points).to eq(2)
  end

  it 'broadcasts the destroyed track so live maps drop the stale route' do
    import = create(:import, user: user)
    track = create(:track, user: user)
    point_on(import: import, track: track, offset: 0)

    expect { Imports::Destroy.new(user, import).call }
      .to(have_broadcasted_to(user).from_channel(TracksChannel)
      .with { |data| expect(data).to include('action' => 'destroyed', 'track_id' => track.id) })
  end
end
