# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261220201000_enqueue_walking_track_repair')

RSpec.describe EnqueueWalkingTrackRepair do
  include ActiveJob::TestHelper

  let(:migration) { described_class.new }
  let(:job) { DataMigrations::ReattachUntrackedPointsJob }

  before do
    ActiveRecord::Base.connection_pool.internal_metadata[described_class::ENQUEUED_KEY] = ''
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
  end

  it 'retries a rejected enqueue and schedules only once across replay' do
    allow(job).to receive(:perform_later).and_return(false)
    expect { migration.migrate(:up) }.to raise_error(/queue rejected/)
    allow(job).to receive(:perform_later).and_call_original

    expect do
      migration.migrate(:up)
      migration.migrate(:down)
      migration.migrate(:up)
    end.to have_enqueued_job(job).with(include_trackless: true).once
  end

  it 'runs just one backfill when both repairs are queued during an upgrade' do
    user = create(:user)
    create(:track, user:)
    create(:point, user:, track_id: nil, timestamp: 1.day.ago.to_i)
    clear_enqueued_jobs

    job.perform_later
    migration.migrate(:up)
    perform_enqueued_jobs(only: job)

    expect(Tracks::ThrottledBackfillJob).to have_been_enqueued.once
  end

  it 'recovers a sparse walk with no previous track and leaves older points untouched' do
    user = create(:user, settings: { 'timezone' => 'UTC', 'minutes_between_routes' => 30, 'visit_radius_meters' => 200,
                                     'visit_min_duration_minutes' => 5 })
    old = walk(user, 13.months.ago)
    recent = walk(user, 10.days.ago)
    clear_enqueued_jobs

    perform_enqueued_jobs { migration.migrate(:up) }

    expect(recent.first.reload.track_id).to be_present
    expect(recent.map { |point| point.reload.track_id }.uniq).to eq([recent.first.track_id])
    expect(old.map { |point| point.reload.track_id }).to all(be_nil)
  end

  it 'does not attach recovered points to a shared track with identical time bounds' do
    user = create(:user)
    start = 10.days.ago.change(usec: 0)
    track = create(:track, user:, tracker_id: 'walk', start_at: start, end_at: start + 60.seconds,
                           original_path: 'LINESTRING(-143 -40,-143.01 -40)')
    create(:shared_link, user:, resource_type: :track, resource_id: track.id)
    2.times do |index|
      create(:point, user:, tracker_id: 'walk', lonlat: "POINT(#{-140 + (index * 0.001)} -40)",
                     timestamp: start.to_i + (index * 60), created_at: 9.days.ago)
    end
    clear_enqueued_jobs

    perform_enqueued_jobs { migration.migrate(:up) }

    expect(track.reload.points).to be_empty
    expect(user.points.where(track_id: nil).count).to eq(2)
  end

  def walk(user, day)
    start = day.beginning_of_day.to_i
    (0..40).map do |step|
      create(:point, user:, tracker_id: 'walk', timestamp: start + step * 180,
                     lonlat: "POINT(#{-140 + step * 90 / 85_276.0} -40.0)", created_at: day)
    end
  end
end
