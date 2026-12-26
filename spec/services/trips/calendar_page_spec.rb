# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Trips::CalendarPage do
  let(:trip) { build(:trip, started_at: Time.utc(2024, 12, 31, 23), ended_at: Time.utc(2025, 3, 31, 22)) }

  it 'counts local dates across daylight saving time and clamps to the last page' do
    dates = described_class.call(trip, timezone: 'Europe/Berlin', page: '999')

    expect(dates.total_count).to eq(91)
    expect(dates.current_page).to eq(2)
    expect(dates.to_a).to eq([Date.new(2025, 4, 1)])
  end

  it 'keeps exactly 90 days on a single page' do
    trip.ended_at -= 1.hour
    dates = described_class.call(trip, timezone: 'Europe/Berlin')
    expect(dates.total_pages).to eq(1)
    expect(dates.size).to eq(90)
  end

  it 'falls back to the first page for invalid parameters' do
    ['-1', '0', 'x', ['2'], '1' * 100].each do |page|
      dates = described_class.call(trip, timezone: 'Europe/Berlin', page: page)
      expect(dates.first).to eq(Date.new(2025, 1, 1))
      expect(dates.last).to eq(Date.new(2025, 3, 31))
    end
  end
end
