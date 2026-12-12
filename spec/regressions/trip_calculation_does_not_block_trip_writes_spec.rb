# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Trip calculation while the trip is edited', :non_transactional do
  {
    Trips::CalculatePathJob => [:calculate_path, ->(trip_id) { [trip_id] }],
    Trips::CalculateDistanceJob => [:calculate_distance, ->(trip_id) { [trip_id, 'km'] }],
    Trips::CalculateCountriesJob => [:calculate_countries, ->(trip_id) { [trip_id, 'km'] }]
  }.each do |job_class, (calculation, arguments)|
    it "lets the trip and its owner be updated while #{job_class.name} runs" do
      user = create(:user)
      trip = create(:trip, user:, skip_calculation_enqueue: true)
      calculating = Queue.new
      finish = Queue.new
      allow(Trips::CalculateAllJob).to receive(:tally_completion)
      allow_any_instance_of(Trip).to receive(calculation) do
        calculating << true
        finish.pop(timeout: 10)
      end

      job = Thread.new { job_class.perform_now(*arguments.call(trip.id)) }
      raise "#{job_class.name} never started calculating" unless calculating.pop(timeout: 10)

      writes = begin
        Trip.transaction do
          Trip.connection.execute("SET LOCAL lock_timeout = '500ms'")
          Trip.where(id: trip.id).update_all(name: 'Renamed while calculating')
          User.update_counters(user.id, points_count: 1)
        end
        :applied
      rescue ActiveRecord::LockWaitTimeout
        :blocked
      end

      expect(writes).to eq(:applied)
    ensure
      begin
        finish&.<< true
        raise "#{job_class.name} did not finish" if job && !job.join(10)
      ensure
        Trip.where(user_id: user.id).delete_all if user
        User.unscoped.where(id: user.id).delete_all if user
      end
    end
  end
end
