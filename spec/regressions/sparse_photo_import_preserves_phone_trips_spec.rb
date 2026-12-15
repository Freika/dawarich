# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Trip detection with a sparse photo import' do
  let(:user) { create(:user, settings: { 'timezone' => 'UTC' }) }
  let(:zone) { ActiveSupport::TimeZone['UTC'] }

  # Made-up locations in the open South Pacific, about 170 km apart.
  let(:home_location) { 'POINT(-140 -40)' }
  let(:away_location) { 'POINT(-138 -40)' }

  def record_point(time, location, tracker_id: 'synthetic-phone', import: nil)
    create(:point, user:, timestamp: time.to_i, lonlat: location, tracker_id:, import:)
  end

  def detect_candidates
    runs = Trips::Detection::AwayPeriods.new(user).call
    Trips::Detection::Candidates.new(runs, time_zone: zone).call
  end

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
    place = create(:place, user:, name: 'Synthetic ocean home', longitude: -140, latitude: -40)
    create(:home, user:, place:, started_on: Date.new(2024, 1, 1))

    record_point(Time.utc(2024, 1, 1, 12), home_location)
    record_point(Time.utc(2024, 2, 1, 6), home_location)
    record_point(Time.utc(2024, 2, 1, 14), away_location)
    record_point(Time.utc(2024, 2, 6, 9), away_location)
    record_point(Time.utc(2024, 2, 6, 18), home_location)
  end

  ['legacy-import-2', ''].each do |photo_device|
    it "preserves a phone trip overlapped by months of sparse photos on device #{photo_device.inspect}" do
      expected_trip = Trips::Detection::Candidates::Candidate.new(
        started_at: Time.utc(2024, 2, 1, 6), ended_at: Time.utc(2024, 2, 6, 18)
      )
      expect(detect_candidates.periods).to eq([expected_trip])

      photo_import = create(:import, user:, source: :immich_api, demo: false,
                                       skip_background_processing: true)
      record_point(Time.utc(2024, 1, 2, 12), away_location, tracker_id: photo_device, import: photo_import)
      record_point(Time.utc(2024, 5, 2, 12), away_location, tracker_id: photo_device, import: photo_import)
      record_point(Time.utc(2024, 5, 3, 12), home_location, tracker_id: photo_device, import: photo_import)

      runs = Trips::Detection::AwayPeriods.new(user).call
      expect(runs.size).to eq(2)
      expect(runs).to all(have_attributes(closed: true))
      expect(runs.map { |run| run.last_far_at - run.first_far_at }.max).to eq(121.days.to_i)

      expect(detect_candidates).to have_attributes(periods: [expected_trip], long_absence: true)
    end
  end

  it 'makes no trip of sparse photos taken during a real absence longer than 90 days' do
    record_point(Time.utc(2024, 3, 1, 14), away_location)
    record_point(Time.utc(2024, 7, 1, 9), away_location)
    record_point(Time.utc(2024, 7, 1, 18), home_location)

    photo_import = create(:import, user:, source: :immich_api, demo: false, skip_background_processing: true)
    record_point(Time.utc(2024, 2, 20, 12), home_location, tracker_id: '', import: photo_import)
    record_point(Time.utc(2024, 3, 10, 12), away_location, tracker_id: '', import: photo_import)
    record_point(Time.utc(2024, 5, 10, 12), away_location, tracker_id: '', import: photo_import)
    record_point(Time.utc(2024, 7, 2, 12), home_location, tracker_id: '', import: photo_import)

    february_trip = Trips::Detection::Candidates::Candidate.new(
      started_at: Time.utc(2024, 2, 1, 6), ended_at: Time.utc(2024, 2, 6, 18)
    )
    expect(detect_candidates).to have_attributes(periods: [february_trip], long_absence: true)
  end
end
