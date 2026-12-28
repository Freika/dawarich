# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Trips::Detection::DayTrips do
  let(:user) { build_stubbed(:user, settings: { 'timezone' => 'Europe/Berlin' }) }
  let(:rules) { instance_double(Trips::Detection::DayTripSettings, hours: 4, excluded_tag_ids: []) }
  let(:start) { Time.utc(2026, 6, 5, 6) }
  let(:finish) { start + 4.hours }

  def outing(from: start, to: finish, first: from + 1.hour, last: from + 2.hours, closed: true)
    Trips::Detection::AwayPeriods::AwayPeriod.new(first, last, from, to, closed)
  end

  def detect(*runs, overnight: [])
    described_class.new(user, rules).call(runs, overnight:)
  end

  it 'accepts the exact duration without requiring a destination visit' do
    expect(detect(outing).sole).to have_attributes(started_at: start, ended_at: finish)
    expect(detect(outing(to: finish - 1.second))).to be_empty
  end

  it 'rejects incomplete runs, ambiguous endpoints and isolated GPS spikes' do
    expect(detect(outing(closed: false), outing(from: nil, first: start, last: finish),
                  outing(to: nil), outing(first: start), outing(last: start + 1.hour))).to be_empty
  end

  it 'uses the local date even when the UTC date changes' do
    expect(detect(outing(from: Time.utc(2026, 6, 4, 23), to: finish))).to have_attributes(size: 1)
    expect(detect(outing(to: Time.utc(2026, 6, 5, 22)))).to be_empty
  end

  it 'uses elapsed time across the spring clock change' do
    # In Berlin 00:30 to 04:30 lasts only three hours.
    from = Time.utc(2026, 3, 28, 23, 30)
    expect(detect(outing(from:, to: from + 3.hours))).to be_empty
  end

  it 'combines overlapping devices and keeps two outings separated by a Home reading' do
    runs = [outing(from: finish, to: finish + 4.hours), outing, outing, outing(from: start - 1.hour)]
    expect(detect(*runs).map { |p| [p.started_at, p.ended_at] })
      .to eq([[start - 1.hour, finish], [finish, finish + 4.hours]])
  end

  it 'gives an existing overnight candidate priority' do
    overnight = Trips::Detection::Candidates::Candidate.new(start - 1.day, start + 1.hour)
    expect(detect(outing, overnight: [overnight])).to be_empty
  end
end
