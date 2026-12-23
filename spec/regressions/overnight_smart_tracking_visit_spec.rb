# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Overnight visits after a smart tracking pause' do
  let(:user) { create(:user) }
  let(:arrived_at) { Time.zone.parse('2026-01-05 22:00:00 UTC') }
  let(:paused_at) { arrived_at + 10.minutes }
  let(:resumed_at) { arrived_at + 10.hours }
  let(:overnight) { [[place.id, arrived_at, resumed_at]] }
  let(:place) do
    # Synthetic location in the Pacific Ocean.
    create(:place, user: user, name: 'Synthetic stop', latitude: -40.0, longitude: -140.0, visit_radius: 100)
  end

  before do
    allow(DawarichSettings).to receive_messages(reverse_geocoding_enabled?: false, store_geodata?: false)
    place
  end

  def fix(at, north_meters = 0, east_meters = 0, anchor: false)
    lonlat = "POINT(#{-140.0 + (east_meters / 85_180.0)} #{-40.0 + (north_meters / 111_195.0)})"
    create(:point, user: user, lonlat: lonlat, timestamp: at.to_i, accuracy: 10,
                   motion_data: anchor ? { 'action' => 'stationary_presence' } : {})
  end

  def detect(ending_at, lookback: Visits::RealtimeDebouncer::LOOKBACK_WINDOW)
    Visits::SmartDetect.new(user, start_at: ending_at - lookback, end_at: ending_at).call
  end

  def detect_day(date)
    day = Time.utc(2026, 1, date)
    Visits::SmartDetect.new(user, start_at: day, end_at: day.end_of_day).call
  end

  def visits = user.visits.reload.order(:started_at).pluck(:place_id, :started_at, :ended_at)
  def rows = user.visits.reload.order(:id).map(&:attributes)

  # A distance filter leaves only two arrival fixes before GPS pauses.
  def arrive(anchor: true)
    [fix(arrived_at), fix(paused_at, anchor: anchor)]
  end

  # The first morning fix is still inside the place radius; the rest are the way out.
  def leave(at = resumed_at)
    [[0, 11], [1, 222], [2, 445]].map { |minutes, meters| fix(at + minutes.minutes, meters) }
  end

  def drive(from, to)
    track = create(:track, user: user)
    create(:track_segment, track: track, transportation_mode: 'driving', confidence_score: 0.9,
                           start_at: from, end_at: to)
  end

  it 'creates the overnight visit when sparse arrival fixes did not yet meet the point minimum' do
    arrive
    detect(paused_at)
    expect(visits).to be_empty

    leave
    detect(resumed_at + 2.minutes)

    expect(visits).to eq(overnight)
  end

  it 'creates it when an earlier visit elsewhere precedes the evening' do
    6.times { |i| fix(arrived_at - 5.hours + (i * 3).minutes, 20_000) }
    [15_000, 10_000, 5_000].each_with_index { |meters, i| fix(arrived_at - 30.minutes + (i * 10).minutes, meters) }
    arrive
    detect(paused_at)
    earlier = rows
    expect(earlier.size).to eq(1)

    leave
    detect(resumed_at + 2.minutes)

    expect(visits.last(1)).to eq(overnight)
    expect(rows.first).to eq(earlier.first)
    expect(rows.size).to eq(2)
  end

  it 'joins a phone that was off without a stop anchor when it resumes at the same place' do
    arrive(anchor: false)
    leave
    detect(resumed_at + 2.minutes)

    expect(visits).to eq(overnight)
  end

  it 'joins a stop that was too short before the pause when tracking woke at the geofence' do
    3.times { |i| fix(arrived_at + i.minutes, anchor: i == 2) }
    detect(arrived_at + 2.minutes)
    expect(visits).to be_empty

    3.times { |i| fix(resumed_at + i.minutes, 160 + (i * 200)) }
    2.times { detect(resumed_at + 2.minutes) }

    expect(visits).to eq(overnight)
  end

  it 'joins when only the first fix after the silence lies outside the visit radius' do
    arrive(anchor: false)
    fix(resumed_at, 130)
    6.times { |i| fix(resumed_at + ((i + 1) * 3).minutes, 35) }
    detect(resumed_at + 18.minutes)
    before = rows

    Visits::Detection::HistoryRedetect.new(user).call

    expect(visits).to eq([[place.id, arrived_at, resumed_at + 18.minutes]])
    expect(rows).to eq(before)
  end

  it 'ignores an anomalous fix recorded during the pause' do
    arrive
    fix(arrived_at + 2.hours, 90_000).update!(anomaly: true)
    leave
    detect(resumed_at + 2.minutes)

    expect(visits).to eq(overnight)
  end

  it 'starts the visit at the evening fragment, not at the approach before it' do
    (1..20).each { |i| fix(arrived_at - i.minutes, i * 400) }
    arrive
    leave
    detect(resumed_at + 2.minutes)

    expect(visits).to eq(overnight)
  end

  it 'finds the same visit as a full re-detection' do
    (1..20).each { |i| fix(arrived_at - i.minutes, i * 400) }
    arrive
    leave
    detect(resumed_at + 2.minutes)
    before = rows

    Visits::Detection::HistoryRedetect.new(user).call

    expect(rows).to eq(before)
  end

  describe 'repeated and neighbouring runs' do
    it 'leaves the visit alone when the window slides forward or the whole day is detected again' do
      arrive
      leave
      detect(resumed_at + 2.minutes)
      before = rows

      [2, 5, 60, 350, 400].each { |minutes| detect(resumed_at + minutes.minutes) }
      [5, 6, 5].each { |date| detect_day(date) }

      expect(visits).to eq(overnight)
      expect(rows).to eq(before)
    end

    it 'creates the visit from whole-day windows that split at midnight' do
      arrive
      leave
      [5, 6, 5, 6].each { |date| detect_day(date) }

      expect(visits).to eq(overnight)
    end

    it 'keeps the visit when its start was trimmed to the end of the drive there' do
      fix(arrived_at - 10.minutes, 5_000)
      arrive
      leave
      drive(arrived_at - 10.minutes, arrived_at + 3.minutes)
      detect(resumed_at + 2.minutes)
      before = rows
      expect(visits).to eq([[place.id, arrived_at + 3.minutes, resumed_at]])

      [2, 5, 350].each { |minutes| detect(resumed_at + minutes.minutes) }

      expect(rows).to eq(before)
    end

    it 'starts the visit at the end of the drive there, as a wider window does' do
      fix(arrived_at - 10.minutes, 5_000)
      arrive
      leave
      drive(arrived_at - 10.minutes, arrived_at - 4.minutes)
      detect(resumed_at + 2.minutes)
      before = rows
      expect(visits).to eq([[place.id, arrived_at - 4.minutes, resumed_at]])

      detect_day(5)
      Visits::Detection::HistoryRedetect.new(user).call

      expect(rows).to eq(before)
    end

    it 'replaces the morning visit that stood before the evening fixes were uploaded' do
      4.times { |i| fix(resumed_at + (i * 3).minutes) }
      detect(resumed_at + 9.minutes)
      expect(visits).to eq([[place.id, resumed_at, resumed_at + 9.minutes]])

      arrive
      2.times { detect(resumed_at + 9.minutes) }

      expect(visits).to eq([[place.id, arrived_at, resumed_at + 9.minutes]])
    end

    it 'survives a re-detection of the month it ends in' do
      pause = Time.utc(2025, 12, 31, 0, 10)
      fix(pause - 5.minutes)
      fix(pause, anchor: true)
      leave(Time.utc(2026, 1, 1, 4))
      fix(Time.utc(2026, 2, 3), 5_000)
      expected = [[place.id, pause - 5.minutes, Time.utc(2026, 1, 1, 4)]]
      detect(Time.utc(2026, 1, 1, 4, 2))
      expect(visits).to eq(expected)

      Time.use_zone('UTC') { Visits::Detection::HistoryRedetect.new(user).call }

      expect(visits).to eq(expected)
    end

    it 'keeps an overnight visit that ends exactly where the next one starts' do
      3.times { |i| fix(arrived_at + (i * 5).minutes, anchor: i == 2) }
      # Tracking woke at the geofence and the user stayed there for a while.
      6.times { |i| fix(resumed_at + (i * 3).minutes, 250) }
      fix(resumed_at + 25.minutes, 5_000)
      detect(resumed_at + 25.minutes)
      before = rows
      expect(user.visits.order(:started_at).pluck(:started_at, :ended_at))
        .to eq([[arrived_at, resumed_at], [resumed_at, resumed_at + 15.minutes]])

      fix(resumed_at + 6.hours + 5.minutes, 9_000)
      detect(resumed_at + 6.hours + 5.minutes)

      expect(rows).to eq(before)
    end

    it 'leaves earlier visits alone when each ends where the next one starts' do
      neighbour = create(:place, user: user, latitude: -40.0 + (250 / 111_195.0), longitude: -140.0)
      earlier = [3, 2, 1].map do |days|
        create(:visit, user: user, place: neighbour, status: :suggested, started_at: arrived_at - days.days,
                       ended_at: arrived_at - (days - 1).days, duration: 1440)
      end
      4.times { |i| fix(arrived_at + (i * 5).minutes) }
      before = earlier.map { |visit| visit.reload.attributes }

      2.times { detect(arrived_at + 15.minutes, lookback: 15.minutes) }

      expect(rows.first(3)).to eq(before)
      expect(visits.last).to eq([place.id, arrived_at, arrived_at + 15.minutes])
    end

    it 'joins several pauses at the same place in one run and does not creep back later' do
      fix(arrived_at - 12.hours)
      fix(arrived_at - 12.hours + 5.minutes, anchor: true)
      arrive
      leave
      [2, 2, 60, 350].each { |minutes| detect(resumed_at + minutes.minutes) }

      expect(visits).to eq([[place.id, arrived_at - 12.hours, resumed_at]])
    end
  end

  describe 'fragments that stay apart' do
    it 'does not join when tracking resumed at another place' do
      arrive
      3.times { |i| fix(resumed_at + i.minutes, 5_000 + (i * 200)) }
      detect(resumed_at + 2.minutes)

      expect(visits).to be_empty
    end

    it 'does not join when the phone was off and resumed outside the visit radius' do
      arrive(anchor: false)
      3.times { |i| fix(resumed_at + i.minutes, 160 + (i * 200)) }
      detect(resumed_at + 2.minutes)

      expect(visits).to be_empty
    end

    it 'does not join when fixes elsewhere lie between the two' do
      arrive
      [1_000, 3_000, 1_000].each_with_index { |meters, i| fix(arrived_at + 2.hours + (i * 10).minutes, meters) }
      leave
      detect(resumed_at + 2.minutes)

      expect(visits).to be_empty
    end

    it 'does not join when a drive covers most of the time between the two' do
      arrive
      leave
      drive(paused_at, resumed_at)
      detect(resumed_at + 2.minutes)

      expect(visits).to be_empty
    end

    it 'looks back at most 24 hours from the window' do
      limit = resumed_at + 2.minutes - 6.hours - 24.hours
      fix(limit - 10.minutes)
      fix(limit - 1.minute, anchor: true)
      leave
      detect(resumed_at + 2.minutes)
      expect(visits).to be_empty

      fix(limit + 1.minute)
      fix(limit + 5.minutes, anchor: true)
      detect(resumed_at + 2.minutes)
      expect(visits).to eq([[place.id, limit + 1.minute, resumed_at]])
    end
  end

  describe 'visits the user owns' do
    def overnight_visit(attributes)
      create(:visit, user: user, place: place, started_at: arrived_at, ended_at: resumed_at,
                     duration: 600, status: :suggested, **attributes)
    end

    { 'confirmed' => { status: :confirmed },
      'renamed and confirmed' => { status: :confirmed, name: 'My own name' },
      'declined' => { status: :declined },
      'deleted' => { deleted_at: Time.utc(2026, 1, 6, 12) } }.each do |state, attributes|
      it "leaves a #{state} overnight visit alone and adds nothing next to it" do
        points = arrive + leave
        visit = overnight_visit(attributes)
        points.first(3).each { |point| point.update!(visit: visit) }
        before = rows

        detect(resumed_at + 2.minutes)
        detect_day(6)

        expect(rows).to eq(before)
        expect(points.first(3).map { |point| point.reload.visit_id }).to all(eq(visit.id))
      end
    end

    it 'does not bring back a deleted evening visit or overlap it' do
      evening = arrive
      visit = overnight_visit(ended_at: paused_at, duration: 10, deleted_at: Time.utc(2026, 1, 5, 23))
      evening.each { |point| point.update!(visit: visit) }
      before = rows
      4.times { |i| fix(resumed_at + (i * 3).minutes) }
      2.times { detect(resumed_at + 9.minutes) }

      expect(rows.first).to eq(before.first)
      expect(visits.drop(1)).to eq([[place.id, paused_at, resumed_at + 9.minutes]])
    end

    it 'keeps the rest of the stay after a confirmed visit when the user stays home for another day' do
      evening = arrive
      own = overnight_visit(status: :confirmed, ended_at: arrived_at + 1.hour, duration: 60)
      evening.each { |point| point.update!(visit: own) }
      (0..126).each { |i| fix(resumed_at + (i * 10).minutes) }
      detect(resumed_at + 1.hour)
      before = user.visits.pluck(:id)
      expect(user.visits.maximum(:started_at)).to eq(own.ended_at)

      [10, 21].each { |hours| detect(resumed_at + hours.hours) }

      expect(user.visits.reload.pluck(:id)).to match_array(before)
      expect(visits.map { |row| row.drop(1) })
        .to eq([[own.started_at, own.ended_at], [own.ended_at, resumed_at + 21.hours]])
    end

    it 'keeps its start when another fix follows the end of the confirmed visit' do
      evening = arrive
      fix(arrived_at + 40.minutes)
      own = overnight_visit(status: :confirmed, ended_at: arrived_at + 30.minutes, duration: 30)
      evening.each { |point| point.update!(visit: own) }
      4.times { |i| fix(resumed_at + (i * 3).minutes) }
      detect(resumed_at + 9.minutes)
      before = rows
      expect(user.visits.maximum(:started_at)).to eq(own.ended_at)

      2.times { detect(resumed_at + 9.minutes) }

      expect(rows).to eq(before)
    end

    it 'keeps its start when the last evening fix is off' do
      evening = [fix(arrived_at), fix(arrived_at + 5.minutes), fix(paused_at, 65)]
      own = overnight_visit(status: :confirmed, ended_at: arrived_at + 30.minutes, duration: 30)
      evening.each { |point| point.update!(visit: own) }
      12.times { |i| fix(resumed_at + (i * 5).minutes, -40) }
      runs = Array.new(6) do
        detect(resumed_at + 55.minutes)
        rows
      end

      expect(visits.last.drop(1)).to eq([own.ended_at, resumed_at + 55.minutes])
      expect(runs.uniq.size).to eq(1)
    end

    it 'keeps its start when the last two evening fixes are off' do
      evening = [0, 0, 110, 40].each_with_index.map { |meters, i| fix(arrived_at + (i * 5).minutes, meters) }
      own = overnight_visit(status: :confirmed, ended_at: arrived_at + 30.minutes, duration: 30)
      evening.each { |point| point.update!(visit: own) }
      12.times { |i| fix(resumed_at + (i * 5).minutes, -40) }
      runs = Array.new(4) do
        detect(resumed_at + 55.minutes)
        rows
      end

      expect(visits.last.drop(1)).to eq([own.ended_at, resumed_at + 55.minutes])
      expect(runs.uniq.size).to eq(1)
    end

    # Fixes from the night before count for the confirmed visit's end, not for the morning's window.
    { 'one confirmed visit' => ['20:50'..'21:30'],
      'two confirmed visits in a row' => ['20:50'..'21:10', '21:10'..'21:30'] }.each do |cut, ranges|
      it "finds the same morning visit on every run after #{cut}" do
        at = ->(time) { Time.zone.parse("2026-01-05 #{time} UTC") }
        { '00:40' => 90, '00:50' => 90, '21:00' => 0, '21:20' => 0, '21:50' => 45 }.each { |time, m| fix(at[time], m) }
        7.times { |i| fix(at['07:30'] + 1.day + (i * 10).minutes, -60) }
        ranges.each do |range|
          own = overnight_visit(status: :confirmed, started_at: at[range.begin], ended_at: at[range.end], duration: 20)
          user.points.where(timestamp: own.started_at.to_i..own.ended_at.to_i).update_all(visit_id: own.id)
        end
        runs = Array.new(4) do
          detect(at['08:30'] + 1.day)
          rows
        end

        expect(visits.last.drop(1)).to eq([at['07:30'] + 1.day, at['08:30'] + 1.day])
        expect(runs.uniq.size).to eq(1)
      end
    end

    # The evening fragment ends on the fix that starts the stored visit, so it must not pass for that visit.
    it 'keeps a visit that starts on the fix that ended the pause' do
      at = ->(time) { Time.zone.parse("2026-01-#{time} UTC") }
      [['05 12:48', 0, 0, true], ['05 19:57', -67, 0, false], ['05 20:06', -91, 0, true], ['06 02:53', 10, 50, true],
       ['06 16:28', 60, -39, false], ['06 16:32', 50, -26, true]].each do |time, north, east, anchor|
        fix(at[time], north, east, anchor: anchor)
      end
      own = overnight_visit(status: :confirmed, started_at: at['05 19:47'], ended_at: at['05 20:19'], duration: 32)
      user.points.where(timestamp: own.started_at.to_i..own.ended_at.to_i).update_all(visit_id: own.id)
      runs = Array.new(4) do
        detect(at['06 19:03'])
        rows
      end

      expect(visits.map { |row| row.drop(1) })
        .to eq([[own.started_at, own.ended_at], [at['06 02:53'], at['06 16:32']]])
      expect(runs.uniq.size).to eq(1)
    end

    it 'keeps a confirmed visit in the silence and does not overlap it' do
      arrive
      own = create(:visit, user: user, status: :confirmed, started_at: arrived_at + 2.hours,
                           ended_at: arrived_at + 3.hours, duration: 60)
      before = own.reload.attributes
      4.times { |i| fix(resumed_at + (i * 3).minutes) }
      2.times { detect(resumed_at + 9.minutes) }

      expect(own.reload.attributes).to eq(before)
      expect(visits.map { |row| row.drop(1) })
        .to eq([[own.started_at, own.ended_at], [own.ended_at, resumed_at + 9.minutes]])
    end
  end
end
