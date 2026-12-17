# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::RecalculateJob, type: :job do
  describe '#perform' do
    let(:user) { create(:user) }
    let(:track) do
      create(:track, user: user).tap do |t|
        2.times { create(:point, user: user).update_column(:track_id, t.id) }
      end
    end

    before do
      allow(ExceptionReporter).to receive(:call)
    end

    it 'recalculates path and distance for the track' do
      expect(Tracks::Recalculator).to receive(:call).with(instance_of(Track))
      described_class.perform_now(track.id)
    end

    it 'uses the Track after-commit broadcast instead of broadcasting twice' do
      expect_any_instance_of(Track).not_to receive(:broadcast_geojson_updated)
      described_class.perform_now(track.id)
    end

    it 'queues in the tracks queue' do
      expect(described_class.new.queue_name).to eq('tracks')
    end

    context 'when every point has left the track' do
      it 'destroys the track instead of storing an empty path' do
        empty_track = create(:track, user: user)

        expect { described_class.perform_now(empty_track.id) }
          .to change { Track.exists?(empty_track.id) }.to(false)
      end
    end

    context 'when a track is left with a single point' do
      it 'destroys it, since one point cannot form a path' do
        thin_track = create(:track, user: user)
        create(:point, user: user).update_column(:track_id, thin_track.id)

        expect { described_class.perform_now(thin_track.id) }
          .to change { Track.exists?(thin_track.id) }.to(false)
      end

      it 'stays quiet when another job deleted the track after it was loaded' do
        thin_track = create(:track, user: user)
        allow(Track).to receive(:find_by).and_wrap_original do |original, *args|
          original.call(*args).tap { |loaded| Track.where(id: loaded.id).delete_all }
        end
        allow(ExceptionReporter).to receive(:call)

        described_class.perform_now(thin_track.id)

        expect(ExceptionReporter).not_to have_received(:call)
      end

      it 'still destroys it when another job updated the track after it was loaded' do
        thin_track = create(:track, user: user)
        create(:point, user: user).update_column(:track_id, thin_track.id)
        allow(Track).to receive(:find_by).and_wrap_original do |original, *args|
          original.call(*args).tap { |loaded| Track.find(loaded.id).touch }
        end
        allow(ExceptionReporter).to receive(:call)

        described_class.perform_now(thin_track.id)

        expect(Track.exists?(thin_track.id)).to be(false)
        expect(ExceptionReporter).not_to have_received(:call)
      end
    end

    context 'when track does not exist' do
      it 'does not raise error' do
        expect { described_class.perform_now(-1) }.not_to raise_error
      end

      it 'does not attempt to recalculate' do
        expect(Tracks::Recalculator).not_to receive(:call)
        described_class.perform_now(-1)
      end
    end

    it 'retries a transient failure and stops after the third attempt' do
      allow(Tracks::Recalculator).to receive(:call).and_raise(ActiveRecord::Deadlocked)

      perform_enqueued_jobs(only: described_class) { described_class.perform_later(track.id) }

      expect(Tracks::Recalculator).to have_received(:call).exactly(3).times
      expect(ExceptionReporter).to have_received(:call).once
    end

    it 'removes a route with only one usable vertex without retrying' do
      points = track.points.order(:id).to_a
      points.last.update_column(:anomaly, true)
      create(:point, user:, track:, motion_data: { 'action' => 'stationary_presence' })

      expect { described_class.perform_now(track.id) }.not_to have_enqueued_job(described_class)

      expect(Track.exists?(track.id)).to be(false)
      expect(points.first.reload.track_id).to be_nil
      expect(ExceptionReporter).not_to have_received(:call)
    end

    context 'when recalculation fails' do
      before do
        allow(Tracks::Recalculator).to receive(:call).and_raise(StandardError, 'Database error')
      end

      it 'does not raise error' do
        expect { described_class.perform_now(track.id) }.not_to raise_error
      end

      it 'reports the exception' do
        described_class.perform_now(track.id)
        expect(ExceptionReporter).to have_received(:call).with(
          instance_of(StandardError),
          "Failed to recalculate track #{track.id}"
        )
      end
    end
  end
end
