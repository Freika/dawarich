# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Trip calculation jobs after account deletion', type: :job do
  let(:user) { create(:user) }
  let!(:trip) { create(:trip, user:) }
  let(:run_token) { SecureRandom.uuid }

  {
    Trips::CalculatePathJob => [:calculate_path, ->(trip_id, token) { [trip_id, token] }],
    Trips::CalculateDistanceJob => [:calculate_distance, ->(trip_id, token) { [trip_id, 'km', token] }],
    Trips::CalculateCountriesJob => [:calculate_countries, ->(trip_id, token) { [trip_id, 'km', token] }]
  }.each do |job_class, (calculation, arguments)|
    it "discards #{job_class.name} for a soft-deleted owner and unlocks the recalculation" do
      pending_key = Trips::CalculateAllJob.pending_key(trip.id, run_token)
      Rails.cache.write(pending_key, 3, raw: true)
      trip.update_columns(last_recalculated_at: Time.current)
      user.mark_as_deleted!

      expect do
        job_class.perform_now(*arguments.call(trip.id, run_token))
      end.not_to(change { trip.reload.attributes.slice('path', 'distance', 'visited_countries') })

      expect(Rails.cache.read(pending_key, raw: true)).to be_nil
      expect(trip.reload.last_recalculated_at).to be_nil
    end

    it "finishes #{job_class.name} when the owner is hard-deleted mid-calculation" do
      pending_key = Trips::CalculateAllJob.pending_key(trip.id, run_token)
      Rails.cache.write(pending_key, 3, raw: true)
      allow_any_instance_of(Trip).to receive(calculation).and_wrap_original do |original, *args|
        user.mark_as_deleted!
        Users::Destroy.new(user).call
        original.call(*args)
      end

      expect do
        job_class.perform_now(*arguments.call(trip.id, run_token))
      end.not_to raise_error

      expect(Rails.cache.read(pending_key, raw: true).to_i).to eq(2)
      expect(User.unscoped.exists?(user.id)).to be(false)
      expect(Trip.exists?(trip.id)).to be(false)
    end
  end
end
