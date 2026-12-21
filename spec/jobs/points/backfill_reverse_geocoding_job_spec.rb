# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Points::BackfillReverseGeocodingJob, type: :job do
  let(:user) { create(:user) }
  let(:import) { create(:import, user:, status: :processing) }
  let!(:points) { create_list(:point, 3, user:, import:) }

  before do
    configure_instance_geocoding
    Sidekiq.redis { |r| points.each { |point| r.del(Point.geocode_dedup_key(point.id)) } }
    clear_enqueued_jobs
  end

  it 'starts after completion, but not on unrelated saves or a failed import' do
    import.update!(status: :failed)
    expect(described_class).not_to have_been_enqueued

    import.update!(status: :completed)
    import.update!(processed: 3)
    expect(described_class).to have_been_enqueued.with(import_id: import.id).once
  end

  it 'leaves a completed import intact if scheduling fails' do
    allow(described_class).to receive(:perform_later).and_raise(RedisClient::CannotConnectError)
    allow(ExceptionReporter).to receive(:call)

    import.update!(status: :completed)

    expect(import.reload).to be_completed
    expect(ExceptionReporter).to have_received(:call).with(an_instance_of(RedisClient::CannotConnectError), anything)
  end

  it 'does not schedule restored imports that skip background processing' do
    import.skip_background_processing = true
    expect { import.update!(status: :completed) }.not_to have_enqueued_job(described_class)
  end

  it 'only queues complete pending points from this import' do
    points.first.update_column(:timestamp, nil)
    points.second.update_column(:reverse_geocoded_at, Time.current)
    other = create(:point, user:)
    Sidekiq.redis { |r| r.del(Point.geocode_dedup_key(other.id)) }
    clear_enqueued_jobs

    expect { described_class.perform_now(import_id: import.id) }.to have_enqueued_job(ReverseGeocodingJob).once
    expect(ReverseGeocodingJob).to have_been_enqueued.with('Point', points.last.id, force: false)
  end

  it 'reserves room for queued work and continues after the last scanned id even when already claimed' do
    stub_const('Points::BackfillReverseGeocodingJob::BATCH_SIZE', 3)
    allow(Sidekiq::Queue).to receive(:new).with('reverse_geocoding').and_return(double(size: 1))
    Point.claim_geocode_ids([points.second.id])

    expect { described_class.perform_now(import_id: import.id) }.to have_enqueued_job(ReverseGeocodingJob).once
    expect(described_class).to have_been_enqueued.with(import_id: import.id, after_id: points.second.id)
    clear_enqueued_jobs
    described_class.perform_now(import_id: import.id, after_id: points.second.id)
    expect(ReverseGeocodingJob).to have_been_enqueued.with('Point', points.last.id, force: false)
    expect(described_class).not_to have_been_enqueued
  end

  it 'defers a full queue without advancing the cursor or claiming a point' do
    allow(Sidekiq::Queue).to receive(:new).with('reverse_geocoding').and_return(double(size: 1_000))
    described_class.perform_now(import_id: import.id, after_id: points.first.id)

    expect(ReverseGeocodingJob).not_to have_been_enqueued
    expect(described_class).to have_been_enqueued.with(import_id: import.id, after_id: points.first.id)
                                                 .at(a_value_within(2.seconds).of(30.seconds.from_now))
    expect(Point.claim_geocode_ids([points.second.id])).to eq([points.second.id])
  end

  it 'shares the dispatch lock with the nightly sweep and retries the same batch' do
    key = "test:geocode:#{SecureRandom.uuid}"
    stub_const('Points::BackfillReverseGeocodingJob::LOCK_KEY', key)
    Sidekiq.redis { |redis| redis.set(key, 'other', ex: 60) }

    Points::NightlyReverseGeocodingJob.perform_now
    described_class.perform_now(import_id: import.id)

    expect(ReverseGeocodingJob).not_to have_been_enqueued
    expect(Points::NightlyReverseGeocodingJob).to have_been_enqueued.with(import_id: nil, after_id: 0)
    expect(described_class).to have_been_enqueued.with(import_id: import.id, after_id: 0)
    expect(Sidekiq.redis { |redis| redis.get(key) }).to eq('other')
  ensure
    Sidekiq.redis { |redis| redis.del(key) }
  end

  it 'retries without claiming points if another dispatcher takes over during the scan' do
    key = "test:geocode:#{SecureRandom.uuid}"
    stub_const('Points::BackfillReverseGeocodingJob::LOCK_KEY', key)
    allow(Point).to receive(:not_reverse_geocoded).and_wrap_original do |query|
      Sidekiq.redis { |redis| redis.set(key, 'replacement', ex: 60) }
      query.call
    end

    described_class.perform_now(import_id: import.id)

    expect(ReverseGeocodingJob).not_to have_been_enqueued
    expect(described_class).to have_been_enqueued.with(import_id: import.id, after_id: 0)
    expect(Sidekiq.redis { |redis| redis.get(key) }).to eq('replacement')
  ensure
    Sidekiq.redis { |redis| redis.del(key) }
  end

  it 'uses the remaining capacity if a scan outlasts the lock TTL' do
    key = "test:geocode:#{SecureRandom.uuid}"
    stub_const('Points::BackfillReverseGeocodingJob::LOCK_KEY', key)
    queue = double(size: 0)
    allow(Sidekiq::Queue).to receive(:new).with('reverse_geocoding').and_return(queue)
    allow(Point).to receive(:not_reverse_geocoded).and_wrap_original do |query|
      Sidekiq.redis { |redis| redis.del(key) }
      allow(queue).to receive(:size).and_return(999)
      query.call
    end

    described_class.perform_now(import_id: import.id)

    expect(ReverseGeocodingJob).to have_been_enqueued.once.with('Point', points.first.id, force: false)
    expect(described_class).to have_been_enqueued.with(import_id: import.id, after_id: points.first.id)
  end

  it 'continues beyond a fully claimed batch' do
    stub_const('Points::BackfillReverseGeocodingJob::BATCH_SIZE', 2)
    Point.claim_geocode_ids(points.first(2).map(&:id))

    perform_enqueued_jobs(only: described_class) { described_class.perform_later(import_id: import.id) }

    expect(ReverseGeocodingJob).to have_been_enqueued.once.with('Point', points.last.id, force: false)
  end

  it 'leaves a smaller queue on a rate-limited provider' do
    configure_instance_geocoding(reverse_geocoding_rps: 1)
    allow(Sidekiq::Queue).to receive(:new).with('reverse_geocoding').and_return(double(size: 29))

    expect { described_class.perform_now(import_id: import.id) }.to have_enqueued_job(ReverseGeocodingJob).once
    expect(described_class).to have_been_enqueued.with(import_id: import.id, after_id: points.first.id)
  end

  it 'does not duplicate an import batch when the nightly sweep reaches the same points' do
    described_class.perform_now(import_id: import.id)
    expect { Points::NightlyReverseGeocodingJob.perform_now }.not_to have_enqueued_job(ReverseGeocodingJob)
  end

  it 'hands off to the existing resume job when a provider pauses between batches' do
    Geocoding::Cooldown.start(Geocoding::Config.resolved_config)
    described_class.perform_now(import_id: import.id, after_id: points.first.id)

    expect(ReverseGeocodingJob).not_to have_been_enqueued
    expect(Points::ResumeReverseGeocodingJob).to have_been_enqueued.once
  end
end
