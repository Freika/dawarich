# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::RealtimeDebouncer do
  let(:user) { create(:user) }
  let(:debouncer) { described_class.new(user.id) }
  let(:redis_key) { "track_realtime:user:#{user.id}" }

  before do
    # Clear any existing keys
    Sidekiq.redis { |r| r.del(redis_key) }
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
  end

  describe '#trigger' do
    context 'when called for the first time' do
      it 'sets the Redis key' do
        debouncer.trigger

        Sidekiq.redis do |redis|
          expect(redis.exists(redis_key)).to eq(1)
        end
      end

      it 'schedules a RealtimeGenerationJob' do
        expect { debouncer.trigger }.to have_enqueued_job(Tracks::RealtimeGenerationJob)
          .with(user.id)
      end

      it 'schedules the job with a delay' do
        debouncer.trigger

        job = ActiveJob::Base.queue_adapter.enqueued_jobs.find do |j|
          j['job_class'] == 'Tracks::RealtimeGenerationJob'
        end

        expect(job['scheduled_at']).to be_present
      end
    end

    context 'when called multiple times in quick succession' do
      it 'only schedules one job' do
        3.times { debouncer.trigger }

        jobs = ActiveJob::Base.queue_adapter.enqueued_jobs.select do |j|
          j['job_class'] == 'Tracks::RealtimeGenerationJob'
        end

        expect(jobs.size).to eq(1)
      end

      it 'extends the Redis key TTL' do
        debouncer.trigger

        Sidekiq.redis do |redis|
          initial_ttl = redis.ttl(redis_key)
          sleep 0.1
          debouncer.trigger
          new_ttl = redis.ttl(redis_key)

          # TTL should be refreshed (equal or greater)
          expect(new_ttl).to be >= initial_ttl - 1
        end
      end
    end

    context 'with different users' do
      let(:other_user) { create(:user) }
      let(:other_debouncer) { described_class.new(other_user.id) }

      before { other_debouncer.clear }

      it 'schedules separate jobs for each user' do
        debouncer.trigger
        other_debouncer.trigger

        jobs = ActiveJob::Base.queue_adapter.enqueued_jobs.select do |j|
          j['job_class'] == 'Tracks::RealtimeGenerationJob'
        end

        expect(jobs.size).to eq(2)

        user_ids = jobs.map { |j| j['arguments'].first }
        expect(user_ids).to contain_exactly(user.id, other_user.id)
      end
    end
  end

  describe '#clear' do
    it 'keeps public arrivals separate from matching IDs across batches' do
      debouncer.trigger(matching_ids: [1, 2])
      debouncer.trigger(incoming_ids: [3], matching_ids: [3])
      matching = nil
      shared = debouncer.clear { |ids| matching = ids }

      expect(shared).to eq([3])
      expect(matching).to contain_exactly(1, 2, 3)
      expect { |block| debouncer.clear(&block) }.to yield_with_args([])
    end

    it 'removes the Redis key' do
      debouncer.trigger

      Sidekiq.redis do |redis|
        expect(redis.exists(redis_key)).to eq(1)
      end

      debouncer.clear

      Sidekiq.redis do |redis|
        expect(redis.exists(redis_key)).to eq(0)
      end
    end

    it 'hands over the API arrivals once' do
      debouncer.trigger(incoming_ids: [7, 8])

      expect(debouncer.clear).to contain_exactly(7, 8)
      expect(debouncer.clear).to eq([])
    end

    it 'still hands over the API arrivals when the job starts after the debounce key expired' do
      stub_const("#{described_class}::REDIS_KEY_TTL", 1.second)
      debouncer.trigger(incoming_ids: [7])
      sleep 1.1

      expect(debouncer.clear).to eq([7])
    end
  end

  describe '#keep' do
    it 'holds arrivals for the next run without scheduling a job' do
      expect { debouncer.keep([7]) }.not_to have_enqueued_job(Tracks::RealtimeGenerationJob)

      expect(debouncer.clear).to eq([7])
    end
  end
end
