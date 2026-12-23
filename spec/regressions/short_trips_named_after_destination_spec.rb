# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Short detected trips are named after their destination' do
  let(:user) { create(:user, :pro_plan, settings: { 'timezone' => 'UTC' }) }
  let(:departure) { Time.utc(2026, 10, 12, 8) }

  around { |example| I18n.with_locale(:en) { example.run } }

  def record_point(time, longitude:, city:)
    # Invented towns in the open ocean, one degree (over 50 km) apart.
    create(:point, user:, timestamp: time.to_i, latitude: -40.0, longitude:,
                   city:, country_name: 'Synthetic Republic', import: nil, velocity: 0)
  end

  [1, 2].each do |nights|
    it "uses the destination for a #{nights}-night trip whose home and destination tie on days" do
      place = create(:place, user:, name: 'Synthetic Home', latitude: -40.0, longitude: -140.0,
                             visit_radius: 500)
      create(:home, user:, place:, started_on: departure.to_date)
      returned_at = departure + nights.days + 12.hours

      record_point(departure, longitude: -140.0, city: 'Synthetic Home Town')
      record_point(departure + 8.hours, longitude: -139.0, city: 'Synthetic Destination')
      record_point(returned_at - 10.hours, longitude: -139.0, city: 'Synthetic Destination')
      record_point(returned_at, longitude: -140.0, city: 'Synthetic Home Town')

      away = Trips::Detection::AwayPeriods.new(user).call
      periods = Trips::Detection::Candidates.new(away, time_zone: ActiveSupport::TimeZone['UTC']).call.periods

      expect(periods.size).to eq(1)
      expect(periods.first).to have_attributes(started_at: departure, ended_at: returned_at)

      trips = Trips::Detection::Reconciler.new(user, periods).call

      expect(trips.size).to eq(1)
      expect(trips.first.name).to eq('Synthetic Destination, Oct 2026')
    end
  end
end
