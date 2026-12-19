# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Trips::Detection::Candidates do
  let(:berlin) { ActiveSupport::TimeZone['Europe/Berlin'] }
  let(:t) { ->(*args) { berlin.local(*args) } }

  def run(first_far, last_far, home_before: nil, home_after: nil, closed: true)
    Trips::Detection::AwayPeriods::AwayPeriod.new(first_far, last_far, home_before, home_after, closed)
  end

  def result_for(*runs, zone: berlin) = described_class.new(runs, time_zone: zone).call
  def periods(*runs, zone: berlin) = result_for(*runs, zone:).periods
  def candidate(started_at, ended_at) = described_class::Candidate.new(started_at, ended_at)

  it 'joins the road when the points at home are within 24 hours' do
    result = periods(run(t[2026, 10, 10, 16], t[2026, 10, 14, 11],
                         home_before: t[2026, 10, 10, 8], home_after: t[2026, 10, 14, 20]))
    expect(result).to eq([candidate(t[2026, 10, 10, 8], t[2026, 10, 14, 20])])
  end

  it 'joins the road when the point at home is exactly 24 hours away' do
    result = periods(run(t[2026, 10, 10, 16], t[2026, 10, 14, 11],
                         home_before: t[2026, 10, 9, 16], home_after: t[2026, 10, 15, 11]))
    expect(result).to eq([candidate(t[2026, 10, 9, 16], t[2026, 10, 15, 11])])
  end

  it 'starts and ends at the far points when home is more than 24 hours away' do
    result = periods(run(t[2026, 10, 10, 16], t[2026, 10, 14, 11],
                         home_before: t[2026, 9, 26, 8], home_after: t[2026, 10, 21, 20]))
    expect(result).to eq([candidate(t[2026, 10, 10, 16], t[2026, 10, 14, 11])])
  end

  # A point at home in the same second as a far point lands inside the run.
  it 'never joins to a point at home that lies inside the far run' do
    result = periods(run(t[2026, 10, 10, 16], t[2026, 10, 14, 11],
                         home_before: t[2026, 10, 12, 9], home_after: t[2026, 10, 10, 16]))
    expect(result).to eq([candidate(t[2026, 10, 10, 16], t[2026, 10, 14, 11])])
  end

  it 'drops a lone far point at 03:00, which has no length' do
    expect(periods(run(t[2026, 10, 11, 3], t[2026, 10, 11, 3]))).to be_empty
  end

  it 'drops five hours of far points surrounded by silence' do
    expect(periods(run(t[2026, 10, 10, 12], t[2026, 10, 10, 17],
                       home_before: t[2026, 9, 26, 8], home_after: t[2026, 10, 17, 20]))).to be_empty
  end

  it 'needs 03:00 between the first and the last far point' do
    expect(periods(run(t[2026, 10, 10, 18], t[2026, 10, 11, 2, 59]))).to be_empty
    expect(periods(run(t[2026, 10, 10, 18], t[2026, 10, 11, 3, 0])).size).to eq(1)
  end

  it 'tests the night on the far points, not on the joined road' do
    expect(periods(run(t[2026, 10, 10, 4], t[2026, 10, 10, 23],
                       home_before: t[2026, 10, 9, 23], home_after: t[2026, 10, 11, 5]))).to be_empty
  end

  it 'drops a run that is not closed' do
    expect(periods(run(t[2026, 10, 10, 16], t[2026, 10, 14, 11], closed: false))).to be_empty
  end

  it 'skips a run longer than 90 days and reports it' do
    expect(result_for(run(t[2026, 1, 1, 12], t[2026, 4, 2, 12])))
      .to have_attributes(periods: [], long_absence: true)
  end

  it 'keeps a run of exactly 90 days' do
    expect(periods(run(t[2026, 1, 1, 12], t[2026, 4, 1, 12])).size).to eq(1)
  end

  # Ruling R3: strictly longer than 90 days is skipped
  it 'keeps exactly 90 elapsed days and skips one second more' do
    start = Time.utc(2026, 1, 1, 12)
    expect(periods(run(start, Time.utc(2026, 4, 1, 12))).size).to eq(1)
    expect(result_for(run(start, Time.utc(2026, 4, 1, 12) + 1.second)))
      .to have_attributes(periods: [], long_absence: true)
  end

  it 'applies the selected limit to both single-device and merged stays' do
    start = Time.utc(2026, 1, 1, 12)
    limit = start + 7.days
    detect = ->(*runs) { described_class.new(runs, time_zone: berlin, max_days: 7).call }

    expect(detect.call(run(start, limit)).periods.size).to eq(1)
    expect(detect.call(run(start, limit + 1.second))).to have_attributes(periods: [], long_absence: true)
    expect(detect.call(run(start, start + 4.days), run(start + 3.days, limit + 1.second)))
      .to have_attributes(periods: [], long_absence: true)
  end

  it 'excludes the roads to and from home when applying a personal limit' do
    start = Time.utc(2026, 1, 1, 12)
    stay = run(start, start + 1.day, home_before: start - 12.hours, home_after: start + 36.hours)
    result = described_class.new([stay], time_zone: berlin, max_days: 1).call

    expect(result.periods).to eq([candidate(start - 12.hours, start + 36.hours)])
  end

  it 'measures 90 days in elapsed time, not calendar days' do
    # 90 days minus 30 minutes across the spring clock change
    expect(periods(run(t[2026, 1, 1, 12], t[2026, 4, 1, 12, 30])).size).to eq(1)
  end

  it 'does not report a long absence for an unfinished run' do
    expect(result_for(run(t[2026, 1, 1, 12], t[2026, 4, 2, 12], closed: false)))
      .to have_attributes(periods: [], long_absence: false)
  end

  it 'does not report a long absence when nothing was skipped' do
    expect(result_for(run(t[2026, 10, 10, 16], t[2026, 10, 14, 11])).long_absence).to be(false)
  end

  # Review Focus 2
  it 'merges overlapping runs from two devices into one period' do
    result = periods(run(t[2026, 10, 10, 16], t[2026, 10, 14, 11]), run(t[2026, 10, 10, 17], t[2026, 10, 14, 13]))
    expect(result).to eq([candidate(t[2026, 10, 10, 16], t[2026, 10, 14, 13])])
  end

  it 'merges runs that only touch' do
    result = periods(run(t[2026, 10, 10, 16], t[2026, 10, 14, 11]), run(t[2026, 10, 14, 11], t[2026, 10, 18, 9]))
    expect(result).to eq([candidate(t[2026, 10, 10, 16], t[2026, 10, 18, 9])])
  end

  it 'keeps the outer end when one run lies inside another' do
    result = periods(run(t[2026, 10, 10, 16], t[2026, 10, 20, 11]), run(t[2026, 10, 12, 17], t[2026, 10, 14, 13]))
    expect(result).to eq([candidate(t[2026, 10, 10, 16], t[2026, 10, 20, 11])])
  end

  it 'merges runs whose joined roads overlap' do
    result = periods(run(t[2026, 10, 10, 16], t[2026, 10, 14, 11], home_after: t[2026, 10, 14, 20]),
                     run(t[2026, 10, 14, 18], t[2026, 10, 16, 9]))
    expect(result).to eq([candidate(t[2026, 10, 10, 16], t[2026, 10, 16, 9])])
  end

  # Ruling R14: the 90-day cap applies to the merged group as well, the night test to the group only
  it 'skips staggered runs of two devices whose union is longer than 90 days' do
    phone = run(t[2026, 1, 1, 12], t[2026, 3, 22, 12])   # 80 days
    car = run(t[2026, 2, 1, 12], t[2026, 4, 22, 12])     # 80 days
    expect(result_for(phone, car)).to have_attributes(periods: [], long_absence: true)
  end

  # A device recorded at home during a run longer than 90 days proves that run is no absence.
  it 'keeps the trips of a device that was at home during a run longer than 90 days' do
    photos = run(t[2026, 1, 1, 12], t[2026, 5, 1, 12]) # 120 days
    first = run(t[2026, 2, 1, 14], t[2026, 2, 6, 9], home_before: t[2026, 2, 1, 6], home_after: t[2026, 2, 6, 18])
    second = run(t[2026, 3, 1, 14], t[2026, 3, 4, 9], home_before: t[2026, 3, 1, 6], home_after: t[2026, 3, 4, 18])
    expect(result_for(photos, first, second))
      .to have_attributes(periods: [candidate(t[2026, 2, 1, 6], t[2026, 2, 6, 18]),
                                    candidate(t[2026, 3, 1, 6], t[2026, 3, 4, 18])], long_absence: true)
  end

  it 'keeps trips that reach over the start or the end of a run longer than 90 days' do
    photos = run(t[2026, 1, 1, 12], t[2026, 5, 1, 12])
    first = run(t[2025, 12, 28, 14], t[2026, 1, 3, 9], home_before: t[2025, 12, 28, 6], home_after: t[2026, 1, 3, 18])
    last = run(t[2026, 4, 29, 14], t[2026, 5, 4, 9], home_before: t[2026, 4, 29, 6], home_after: t[2026, 5, 4, 18])
    expect(periods(photos, first, last)).to eq([candidate(t[2025, 12, 28, 6], t[2026, 1, 3, 18]),
                                                candidate(t[2026, 4, 29, 6], t[2026, 5, 4, 18])])
  end

  it 'keeps a trip whose road home reaches into a run longer than 90 days' do
    photos = run(t[2026, 1, 1, 12], t[2026, 5, 1, 12])
    trip = run(t[2025, 12, 27, 14], t[2025, 12, 31, 20], home_before: t[2025, 12, 27, 6], home_after: t[2026, 1, 1, 18])
    expect(periods(photos, trip)).to eq([candidate(t[2025, 12, 27, 6], t[2026, 1, 1, 18])])
  end

  it 'makes no trip of a short run inside a real absence longer than 90 days' do
    absence = run(t[2026, 1, 1, 12], t[2026, 5, 1, 12], home_before: t[2026, 1, 1, 6], home_after: t[2026, 5, 1, 20])
    camera = run(t[2026, 2, 1, 12], t[2026, 2, 6, 12], home_before: t[2025, 12, 24, 18], home_after: t[2026, 5, 2, 10])
    never_home = run(t[2026, 3, 1, 12], t[2026, 3, 6, 12])
    expect(result_for(absence, camera, never_home)).to have_attributes(periods: [], long_absence: true)
  end

  it 'needs the device at home during every run longer than 90 days around the trip' do
    absence = run(t[2026, 3, 1, 12], t[2026, 7, 1, 12])
    photos = run(t[2026, 1, 1, 12], t[2026, 8, 1, 12])
    camera = run(t[2026, 4, 1, 12], t[2026, 4, 6, 12], home_before: t[2026, 2, 20, 18], home_after: t[2026, 7, 3, 10])
    expect(periods(absence, photos, camera)).to be_empty
  end

  it 'keeps a short run inside an unfinished run longer than 90 days' do
    open_run = run(t[2026, 1, 1, 12], t[2026, 5, 1, 12], closed: false)
    expect(result_for(open_run, run(t[2026, 2, 1, 12], t[2026, 2, 6, 12])))
      .to have_attributes(periods: [candidate(t[2026, 2, 1, 12], t[2026, 2, 6, 12])], long_absence: false)
  end

  it 'finds the night in the merged far span of runs that have none alone' do
    evening = run(t[2026, 10, 10, 18], t[2026, 10, 10, 23], home_after: t[2026, 10, 11, 5])
    morning = run(t[2026, 10, 11, 4], t[2026, 10, 11, 12])
    expect(periods(evening, morning)).to eq([candidate(t[2026, 10, 10, 18], t[2026, 10, 11, 12])])
  end

  it 'keeps separate runs apart, sorted by start' do
    result = periods(run(t[2026, 10, 20, 16], t[2026, 10, 22, 11]), run(t[2026, 10, 10, 16], t[2026, 10, 12, 11]))
    expect(result).to eq([candidate(t[2026, 10, 10, 16], t[2026, 10, 12, 11]),
                          candidate(t[2026, 10, 20, 16], t[2026, 10, 22, 11])])
  end

  # Review Focus 4
  it 'uses the given zone for the night' do
    utc = ActiveSupport::TimeZone['UTC']
    first = Time.utc(2026, 10, 10, 23) # 01:00 in Berlin
    last = Time.utc(2026, 10, 11, 2)   # 04:00 in Berlin
    expect(periods(run(first, last), zone: utc)).to be_empty
    expect(periods(run(first, last), zone: berlin).size).to eq(1)
  end

  it 'finds the night when the clocks go forward and back' do
    expect(periods(run(t[2026, 3, 28, 20], t[2026, 3, 29, 9])).size).to eq(1)    # 02:00 → 03:00
    expect(periods(run(t[2026, 10, 24, 20], t[2026, 10, 25, 9])).size).to eq(1)  # 03:00 → 02:00
  end

  it 'finds 03:00 itself on the days the clocks change' do
    expect(periods(run(t[2026, 3, 29, 3, 0], t[2026, 3, 29, 3, 30])).size).to eq(1)
    expect(periods(run(t[2026, 10, 25, 3, 0], t[2026, 10, 25, 3, 30])).size).to eq(1)
  end

  # Ruling R15: Helsinki falls back at 04:00, so 03:00 happens twice on 2026-10-25
  it 'counts the second 03:00 when the clocks fall back across it' do
    helsinki = ActiveSupport::TimeZone['Europe/Helsinki']
    first_far = Time.utc(2026, 10, 25, 0, 30) # 03:30 EEST, after the first 03:00
    expect(periods(run(first_far, helsinki.local(2026, 10, 25, 23)), zone: helsinki).size).to eq(1)
  end
end
