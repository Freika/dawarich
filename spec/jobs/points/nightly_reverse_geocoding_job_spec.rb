# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Points::NightlyReverseGeocodingJob, type: :job do
  describe '#perform' do
    let(:user) { create(:user) }

    before do
      ActiveJob::Base.queue_adapter.enqueued_jobs.clear
      Point.delete_all
      Sidekiq.redis { |r| r.keys('geocode:enq:*').each { |k| r.del(k) } }
    end

    context 'when reverse geocoding is disabled' do
      let!(:point_without_geocoding) do
        create(:point, user: user, reverse_geocoded_at: nil)
      end

      it 'does not process any points' do
        expect_any_instance_of(Point).not_to receive(:async_reverse_geocode)

        described_class.perform_now
      end

      it 'returns early without querying points' do
        allow(Point).to receive(:not_reverse_geocoded)

        described_class.perform_now

        expect(Point).not_to have_received(:not_reverse_geocoded)
      end

      it 'does not enqueue any ReverseGeocodingJob jobs' do
        expect { described_class.perform_now }.not_to have_enqueued_job(ReverseGeocodingJob)
      end
    end

    context 'when resolving the geocoding config' do
      before { configure_instance_geocoding }

      it 'resolves the config once per run, not per user or per point' do
        other_user = create(:user)
        create_list(:point, 2, user: user, reverse_geocoded_at: nil)
        create_list(:point, 2, user: other_user, reverse_geocoded_at: nil)
        allow(Geocoding::Config).to receive(:resolved_config).and_call_original

        described_class.perform_now

        expect(Geocoding::Config).to have_received(:resolved_config).once
      end
    end

    context 'when reverse geocoding is enabled' do
      before { configure_instance_geocoding }

      context 'with no points needing reverse geocoding' do
        let!(:geocoded_point) do
          create(:point, user: user, reverse_geocoded_at: 1.day.ago)
        end

        it 'does not process any points' do
          expect_any_instance_of(Point).not_to receive(:async_reverse_geocode)

          described_class.perform_now
        end

        it 'does not enqueue any ReverseGeocodingJob jobs' do
          expect { described_class.perform_now }.not_to have_enqueued_job(ReverseGeocodingJob)
        end
      end

      context 'with points needing reverse geocoding' do
        let(:user2) { create(:user) }
        let!(:point_without_geocoding1) do
          create(:point, user: user, reverse_geocoded_at: nil)
        end
        let!(:point_without_geocoding2) do
          create(:point, user: user, reverse_geocoded_at: nil)
        end
        let!(:point_without_geocoding3) do
          create(:point, user: user2, reverse_geocoded_at: nil)
        end
        let!(:geocoded_point) do
          create(:point, user: user, reverse_geocoded_at: 1.day.ago)
        end

        before do
          Sidekiq.redis { |r| r.keys('geocode:enq:*').each { |k| r.del(k) } }
        end

        it 'processes all points that need reverse geocoding' do
          expect { described_class.perform_now }.to have_enqueued_job(ReverseGeocodingJob).exactly(3).times
        end

        it 'enqueues jobs with force: false to preserve the dedup guard' do
          expect { described_class.perform_now }
            .to have_enqueued_job(ReverseGeocodingJob)
            .with('Point', point_without_geocoding1.id, force: false)
            .and have_enqueued_job(ReverseGeocodingJob)
            .with('Point', point_without_geocoding2.id, force: false)
            .and have_enqueued_job(ReverseGeocodingJob)
            .with('Point', point_without_geocoding3.id, force: false)
        end

        it 'keeps pending claims instead of enqueueing duplicates' do
          Sidekiq.redis do |r|
            [point_without_geocoding1, point_without_geocoding2, point_without_geocoding3].each do |p|
              r.set(Point.geocode_dedup_key(p.id), 1, ex: 86_400)
            end
          end

          expect { described_class.perform_now }.not_to have_enqueued_job(ReverseGeocodingJob)
        end

        it 'skips legacy points without time or coordinates, including cache invalidation' do
          incomplete_user = create(:user)
          untimed, unlocated = create_list(:point, 2, user: incomplete_user)
          untimed.update_column(:timestamp, nil)
          unlocated.update_column(:lonlat, nil)
          Sidekiq.redis { |r| r.del(Point.geocode_dedup_key(untimed.id), Point.geocode_dedup_key(unlocated.id)) }
          clear_enqueued_jobs
          allow(Cache::InvalidateUserCaches).to receive(:new).and_call_original

          expect { described_class.perform_now }.to have_enqueued_job(ReverseGeocodingJob).exactly(3).times
          expect(Cache::InvalidateUserCaches).not_to have_received(:new).with(incomplete_user.id)
        end

        it 'invalidates caches for all affected users' do
          allow(Cache::InvalidateUserCaches).to receive(:new).and_call_original

          described_class.perform_now

          # Verify that cache invalidation service was instantiated for both users
          expect(Cache::InvalidateUserCaches).to have_received(:new).with(user.id)
          expect(Cache::InvalidateUserCaches).to have_received(:new).with(user2.id)
        end

        it 'invalidates caches for the correct users' do
          cache_service1 = instance_double(Cache::InvalidateUserCaches)
          cache_service2 = instance_double(Cache::InvalidateUserCaches)

          allow(Cache::InvalidateUserCaches).to receive(:new).with(user.id).and_return(cache_service1)
          allow(Cache::InvalidateUserCaches).to receive(:new).with(user2.id).and_return(cache_service2)
          allow(cache_service1).to receive(:call)
          allow(cache_service2).to receive(:call)

          described_class.perform_now

          expect(cache_service1).to have_received(:call)
          expect(cache_service2).to have_received(:call)
        end

        it 'does not invalidate caches multiple times for the same user' do
          cache_service = instance_double(Cache::InvalidateUserCaches)

          allow(Cache::InvalidateUserCaches).to receive(:new).with(user.id).and_return(cache_service)
          allow(Cache::InvalidateUserCaches).to receive(:new).with(user2.id).and_return(
            instance_double(
              Cache::InvalidateUserCaches, call: nil
            )
          )
          allow(cache_service).to receive(:call)

          described_class.perform_now

          expect(cache_service).to have_received(:call).once
        end
      end
    end

    context 'when the provider is over its limit' do
      before do
        configure_instance_geocoding
        create_list(:point, 2, user: user, reverse_geocoded_at: nil)
        Geocoding::Cooldown.start(Geocoding::Config.resolved_config)
      end

      it 'queues no lookups that would only be skipped' do
        expect { described_class.perform_now }.not_to have_enqueued_job(ReverseGeocodingJob)
      end

      it 'resumes the backlog when the cooldown ends instead' do
        expect { described_class.perform_now }.to have_enqueued_job(Points::ResumeReverseGeocodingJob)
      end
    end

    describe 'queue configuration' do
      it 'uses the reverse_geocoding queue' do
        expect(described_class.queue_name).to eq('reverse_geocoding')
      end
    end

    describe 'error handling' do
      before { configure_instance_geocoding }

      let!(:point_without_geocoding) do
        create(:point, user: user, reverse_geocoded_at: nil)
      end

      it 'releases the claim and propagates an enqueue failure for retry' do
        Sidekiq.redis { |r| r.del(Point.geocode_dedup_key(point_without_geocoding.id)) }
        allow(ActiveJob).to receive(:perform_all_later).and_raise(RedisClient::CannotConnectError)

        expect { described_class.perform_now }.to raise_error(RedisClient::CannotConnectError)
        expect(Point.claim_geocode_ids([point_without_geocoding.id])).to eq([point_without_geocoding.id])
      end
    end

    context 'when the environment pins a provider' do
      before do
        ENV['PHOTON_API_HOST'] = 'photon.pinned.example.com'
        InstanceSettings::Resolver.reset!
      end

      it 'enqueues geocoding for the points of every user' do
        other_user = create(:user)
        point = create(:point, user: user, reverse_geocoded_at: nil)
        other_point = create(:point, user: other_user, reverse_geocoded_at: nil)

        described_class.perform_now

        expect(ReverseGeocodingJob).to have_been_enqueued.with('Point', point.id, force: false)
        expect(ReverseGeocodingJob).to have_been_enqueued.with('Point', other_point.id, force: false)
      end
    end

    context 'when only a per-user geocoding setting exists' do
      it 'does not enqueue geocoding' do
        create(:service_setting, :active, user: user)
        create(:point, user: user, reverse_geocoded_at: nil)

        expect { described_class.perform_now }.not_to have_enqueued_job(ReverseGeocodingJob)
      end
    end
  end
end
