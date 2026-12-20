# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261216130000_enqueue_track_stop_edges_repair.rb')

RSpec.describe EnqueueTrackStopEdgesRepair do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:migration) { described_class.new }
  let(:user) { create(:user, settings: { 'timezone' => 'UTC', 'minutes_between_routes' => 30 }) }
  let(:start_timestamp) { 10.days.ago.beginning_of_day.to_i }

  # Thirty minutes of walking, a 10-minute stop and thirty more minutes, one report a minute,
  # 60 m apart. Made-up coordinates in the South Pacific.
  let(:offsets) { (0..30).map { |step| step * 60 } + [1_800] * 10 + (1..30).map { |step| 1_800 + step * 60 } }
  let!(:feed) do
    offsets.each_with_index.map do |meters, index|
      create(:point, user:, tracker_id: 'synthetic-walk', timestamp: start_timestamp + index * 60,
                     created_at: 9.days.ago, lonlat: "POINT(#{-140 + meters / 85_276.0} -40.0)")
    end
  end

  # The tracks 1.25.0 built: both end one report before the stop and start one after it.
  let!(:arrival) { track_over(feed[0..28]) }
  let!(:departure) { track_over(feed[42..]) }

  before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

  it 'gives the points next to a stop back to the tracks, also when rolled back and replayed' do
    perform_enqueued_jobs do
      migration.migrate(:up)
      migration.migrate(:down)
      migration.migrate(:up)
    end

    expect(feed[0..30].map { |point| point.reload.track_id }.uniq).to eq([feed.first.track_id])
    expect(feed[40..].map { |point| point.reload.track_id }.uniq).to eq([feed.last.track_id])
    expect([feed.first.track_id, feed.last.track_id]).to match_array(user.tracks.ids)
    expect(user.tracks.count).to eq(2)
  end

  it 'retains a shared route without extending the published section on an upgrade' do
    link = create(:shared_link, user:, resource_type: :track, resource_id: arrival.id)
    original = arrival.points.ids

    perform_enqueued_jobs { migration.migrate(:up) }

    expect(link.reload.resource_id).to eq(arrival.id)
    expect(arrival.reload.points.ids).to match_array(original)
    expect(feed[29].reload.track_id).to be_present
    expect(feed[30].reload.track_id).not_to eq(arrival.id)
  end

  it 'joins the points given back even when a busy queue resolves the boundaries hours later' do
    perform_enqueued_jobs(except: Tracks::BoundaryResolverJob) { migration.migrate(:up) }
    travel_to(3.hours.from_now) { perform_enqueued_jobs }

    expect(user.tracks.count).to eq(2)
  end

  it 'queues the repair only once when the migration runs again' do
    expect do
      migration.migrate(:up)
      migration.migrate(:up)
    end.to have_enqueued_job(DataMigrations::ReattachUntrackedPointsJob).exactly(:once)
  end

  it 'finishes when the job queue is unreachable and queues the repair on a rerun' do
    allow(DataMigrations::ReattachUntrackedPointsJob)
      .to receive(:perform_later).and_raise(StandardError, 'Connection refused')
    allow(Rails.logger).to receive(:warn)

    expect { migration.migrate(:up) }.not_to raise_error
    expect(Rails.logger).to have_received(:warn).with(/DataMigrations::ReattachUntrackedPointsJob\.perform_later/)

    allow(DataMigrations::ReattachUntrackedPointsJob).to receive(:perform_later).and_call_original
    expect { described_class.new.migrate(:up) }.to have_enqueued_job(DataMigrations::ReattachUntrackedPointsJob)
  end

  def track_over(points)
    coordinates = points.map { |point| "#{point.lon} #{point.lat}" }.join(', ')
    create(:track, user:, tracker_id: 'synthetic-walk', original_path: "LINESTRING(#{coordinates})",
                   start_at: Time.zone.at(points.first.timestamp), end_at: Time.zone.at(points.last.timestamp),
                   created_at: 9.days.ago).tap do |track|
      Point.where(id: points.map(&:id)).update_all(track_id: track.id)
    end
  end
end
