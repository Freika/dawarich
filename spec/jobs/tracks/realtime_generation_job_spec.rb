# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::RealtimeGenerationJob, type: :job do
  describe '#perform' do
    let(:user) { create(:user, settings: { 'minutes_between_routes' => 30, 'meters_between_routes' => 500 }) }

    before do
      allow(Tracks::RealtimeDebouncer).to receive(:new).and_return(
        instance_double(Tracks::RealtimeDebouncer, clear: [])
      )
    end

    context 'when user exists and is active' do
      it 'clears the debounce key' do
        debouncer = instance_double(Tracks::RealtimeDebouncer, clear: [])
        allow(Tracks::RealtimeDebouncer).to receive(:new).with(user.id).and_return(debouncer)

        described_class.perform_now(user.id)

        expect(debouncer).to have_received(:clear)
      end

      it 'calls the incremental generator' do
        generator = instance_double(Tracks::IncrementalGenerator, call: true)
        allow(Tracks::IncrementalGenerator).to receive(:new).with(user).and_return(generator)

        described_class.perform_now(user.id)

        expect(generator).to have_received(:call)
      end
    end

    context 'when user is in trial status' do
      let(:trial_user) { create(:user, :trial) }

      it 'processes the user' do
        generator = instance_double(Tracks::IncrementalGenerator, call: true)
        allow(Tracks::IncrementalGenerator).to receive(:new).with(trial_user).and_return(generator)

        described_class.perform_now(trial_user.id)

        expect(generator).to have_received(:call)
      end
    end

    context 'when user is inactive' do
      let(:inactive_user) do
        user = create(:user)
        user.update!(status: :inactive, active_until: 1.day.ago)
        user
      end

      it 'does not call the incremental generator' do
        allow(Tracks::IncrementalGenerator).to receive(:new)

        described_class.perform_now(inactive_user.id)

        expect(Tracks::IncrementalGenerator).not_to have_received(:new)
      end

      it 'still clears the debounce key' do
        debouncer = instance_double(Tracks::RealtimeDebouncer, clear: [])
        allow(Tracks::RealtimeDebouncer).to receive(:new).with(inactive_user.id).and_return(debouncer)

        described_class.perform_now(inactive_user.id)

        expect(debouncer).to have_received(:clear)
      end
    end

    context 'when user does not exist' do
      it 'does not raise an error' do
        expect { described_class.perform_now(-1) }.not_to raise_error
      end

      it 'does not call the incremental generator' do
        allow(Tracks::IncrementalGenerator).to receive(:new)

        described_class.perform_now(-1)

        expect(Tracks::IncrementalGenerator).not_to have_received(:new)
      end

      it 'still clears the debounce key' do
        debouncer = instance_double(Tracks::RealtimeDebouncer, clear: [])
        allow(Tracks::RealtimeDebouncer).to receive(:new).with(-1).and_return(debouncer)

        described_class.perform_now(-1)

        expect(debouncer).to have_received(:clear)
      end
    end

    context 'when an error occurs' do
      before do
        allow(Tracks::IncrementalGenerator).to receive(:new).and_raise(StandardError, 'Test error')
        allow(ExceptionReporter).to receive(:call)
      end

      it 'reports the exception' do
        described_class.perform_now(user.id)

        expect(ExceptionReporter).to have_received(:call).with(
          instance_of(StandardError),
          "Failed real-time track generation for user #{user.id}"
        )
      end

      it 'does not raise the error' do
        expect { described_class.perform_now(user.id) }.not_to raise_error
      end
    end

    context 'when track generation hits a statement timeout' do
      let(:timeout_error) { ActiveRecord::QueryCanceled.new('canceling statement due to statement timeout') }
      let(:generator) { instance_double(Tracks::IncrementalGenerator) }

      before do
        allow(generator).to receive(:call).and_raise(timeout_error)
        allow(Tracks::IncrementalGenerator).to receive(:new).with(user).and_return(generator)
        allow(ExceptionReporter).to receive(:call)
      end

      it 'retries the generation job without reporting the transient failure' do
        expect { described_class.perform_now(user.id) }
          .to have_enqueued_job(described_class).with(user.id)

        expect(ExceptionReporter).not_to have_received(:call)
      end

      it 'retries with the same API arrivals' do
        expect { described_class.perform_now(user.id, [42], [43]) }
          .to have_enqueued_job(described_class).with(user.id, [42], [43])
      end

      it 'reports the failure once after three attempts' do
        allow(Rails.logger).to receive(:error)

        perform_enqueued_jobs { described_class.perform_later(user.id) }

        expect(generator).to have_received(:call).exactly(3).times
        expect(ExceptionReporter).to have_received(:call).once.with(
          timeout_error,
          "Failed real-time track generation for user #{user.id} after retries"
        )
      end
    end

    context 'when track generation deadlocks' do
      let(:deadlock_error) { ActiveRecord::Deadlocked.new('deadlock detected') }

      before do
        generator = instance_double(Tracks::IncrementalGenerator)
        allow(generator).to receive(:call).and_raise(deadlock_error)
        allow(Tracks::IncrementalGenerator).to receive(:new).with(user).and_return(generator)
        allow(ExceptionReporter).to receive(:call)
      end

      it 'retries the generation job without reporting the transient failure' do
        expect { described_class.perform_now(user.id) }
          .to have_enqueued_job(described_class).with(user.id)

        expect(ExceptionReporter).not_to have_received(:call)
      end
    end

    context 'when the per-user lock is held by a concurrent job' do
      let(:debouncer) { instance_double(Tracks::RealtimeDebouncer, clear: [], trigger: true) }
      let(:timeout_error) do
        Tracks::PerUserLock::AcquisitionTimeout.new(
          "Tracks::PerUserLock: could not acquire lock for user_id=#{user.id} within 30.0s"
        )
      end

      before do
        allow(Tracks::RealtimeDebouncer).to receive(:new).with(user.id).and_return(debouncer)
        generator = instance_double(Tracks::IncrementalGenerator)
        allow(generator).to receive(:call).and_raise(timeout_error)
        allow(Tracks::IncrementalGenerator).to receive(:new).with(user).and_return(generator)
        allow(ExceptionReporter).to receive(:call)
      end

      it 'does not report the contention to Sentry/GlitchTip' do
        described_class.perform_now(user.id)

        expect(ExceptionReporter).not_to have_received(:call)
      end

      it 'does not raise the error' do
        expect { described_class.perform_now(user.id) }.not_to raise_error
      end

      it 'preserves separate sharing and matching permissions on retry' do
        described_class.perform_now(user.id, [1], [1, 2])
        expect(debouncer).to have_received(:trigger).with(incoming_ids: [1], matching_ids: [1, 2])
      end

      it 're-arms the debouncer so the points are retried after the holder releases' do
        described_class.perform_now(user.id)

        expect(debouncer).to have_received(:trigger)
      end
    end

    describe 'reverse geocoding enqueueing' do
      def reset_dedup_keys
        Sidekiq.redis { |r| r.keys('geocode:enq:*').each { |k| r.del(k) } }
      end

      let(:geocoding_configured) { true }

      before do
        configure_instance_geocoding if geocoding_configured
        allow(DawarichSettings).to receive(:store_geodata?).and_return(true)
        allow(Tracks::IncrementalGenerator).to receive(:new).and_return(
          instance_double(Tracks::IncrementalGenerator, call: true)
        )
        reset_dedup_keys
      end

      it 'enqueues only points created in the last 5 minutes' do
        old_point = create(:point, user: user, reverse_geocoded_at: nil)
        old_point.update_columns(created_at: 10.minutes.ago)
        recent_point = create(:point, user: user, reverse_geocoded_at: nil)
        reset_dedup_keys

        expect { described_class.perform_now(user.id) }
          .to have_enqueued_job(ReverseGeocodingJob).exactly(1).times
          .and have_enqueued_job(ReverseGeocodingJob).with('Point', recent_point.id, force: false)
      end

      it 'resolves the geocoding config once for the whole batch' do
        create_list(:point, 3, user: user, reverse_geocoded_at: nil)
        reset_dedup_keys
        allow(Geocoding::Config).to receive(:for).and_call_original

        described_class.perform_now(user.id)

        expect(Geocoding::Config).to have_received(:for).once
      end

      it 'does not enqueue already-geocoded points' do
        create(:point, user: user, reverse_geocoded_at: 1.minute.ago)
        reset_dedup_keys

        expect { described_class.perform_now(user.id) }
          .not_to have_enqueued_job(ReverseGeocodingJob)
      end

      context 'when reverse geocoding is disabled' do
        let(:geocoding_configured) { false }

        it 'does not enqueue' do
          create(:point, user: user, reverse_geocoded_at: nil)
          reset_dedup_keys

          expect { described_class.perform_now(user.id) }
            .not_to have_enqueued_job(ReverseGeocodingJob)
        end
      end
    end
  end

  describe 'API arrivals that got no track' do
    let(:user) { create(:user) }
    let(:debouncer) { Tracks::RealtimeDebouncer.new(user.id) }

    after { debouncer.clear }

    it 'wait for the next run unless they are outside the generation lookback' do
      lone = create(:point, user:, timestamp: 5.minutes.ago.to_i)
      old = create(:point, user:, timestamp: 7.hours.ago.to_i)
      clock_ahead = create(:point, user:, timestamp: 3.days.from_now.to_i)

      described_class.perform_now(user.id, [lone.id, old.id, clock_ahead.id])

      expect(debouncer.clear).to eq([lone.id])
    end
  end
end
