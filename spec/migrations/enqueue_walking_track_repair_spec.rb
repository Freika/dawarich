# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261220201000_enqueue_walking_track_repair')

RSpec.describe EnqueueWalkingTrackRepair do
  include ActiveJob::TestHelper

  let(:migration) { described_class.new }
  let(:job) { DataMigrations::ReattachUntrackedPointsJob }

  before do
    ActiveRecord::Base.connection_pool.internal_metadata[described_class::ENQUEUED_KEY] = 'false'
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

  def walk(user, day)
    start = day.beginning_of_day.to_i
    (0..40).map do |step|
      create(:point, user:, tracker_id: 'walk', timestamp: start + step * 180,
                     lonlat: "POINT(#{-140 + step * 90 / 85_276.0} -40.0)", created_at: day)
    end
  end
end
