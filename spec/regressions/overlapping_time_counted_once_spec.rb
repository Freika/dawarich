# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Overlapping visits and tracks count each minute once' do
  let(:user) { create(:user, settings: { 'timezone' => 'Europe/Berlin' }) }
  let(:zone) { ActiveSupport::TimeZone['Europe/Berlin'] }

  def at(day, hour, minute = 0) = zone.local(2024, 1, day, hour, minute)

  def visit(from, to, **attributes)
    create(:visit, user:, started_at: from, ended_at: to, duration: ((to - from) / 60).to_i, **attributes)
  end

  def track(from, to, **attributes)
    create(:track, user:, start_at: from, end_at: to, duration: (to - from).to_i,
                   **{ dominant_mode: :walking }.merge(attributes))
  end

  def summaries(from, to)
    Timeline::DayAssembler.new(user, privacy_zone_masker: Maps::PrivacyZoneMasker.none, start_at: from.iso8601,
                                     end_at: to.iso8601).call.to_h { |day| [day[:date], day[:summary]] }
  end

  def calendar_minutes(day)
    Timeline::MonthSummary.new(user:, month: '2024-01').call[:days].fetch(day)[:tracked_seconds] / 60
  end

  def insights_hours
    Insights::TimeShares.new(user, 2024, today: Date.new(2024, 1, 31)).call.hours
  end

  it 'counts a visit inside another one once' do
    visit(at(15, 8), at(15, 12))
    visit(at(15, 9), at(15, 10), place: create(:place, user:))

    expect(summaries(at(15, 0), at(15, 23))['2024-01-15'][:time_stationary_minutes]).to eq(240)
    expect(calendar_minutes('2024-01-15')).to eq(240)
    expect(insights_hours).to include(places: 4.0, no_data: 740.0)
  end

  def segment(track, from, to, mode, **attributes)
    create(:track_segment, track:, transportation_mode: mode, start_at: from, end_at: to,
                           start_index: from.to_i % 100_000, end_index: to.to_i % 100_000, **attributes)
  end

  it 'gives visits priority during a recognised walk, including a visit that outlasts it' do
    segment(track(at(15, 8), at(15, 10)), at(15, 8), at(15, 10), :walking, confidence_score: 0.9)
    visit(at(15, 8, 30), at(15, 9))
    visit(at(15, 9, 30), at(15, 11))

    expect(summaries(at(15, 0), at(15, 23))['2024-01-15'])
      .to include(time_moving_minutes: 60, time_stationary_minutes: 120)
    expect(calendar_minutes('2024-01-15')).to eq(180)
    expect(insights_hours).to include(moving: 1.0, places: 2.0)
  end

  it 'keeps a working day inside a single high-confidence drive' do
    drive = track(at(15, 8), at(15, 18), dominant_mode: :driving)
    segment(drive, at(15, 8), at(15, 18), :driving, confidence_score: 0.9)
    visit(at(15, 9), at(15, 17), status: :confirmed)

    expect(summaries(at(15, 0), at(15, 23))['2024-01-15'])
      .to include(time_moving_minutes: 120, time_stationary_minutes: 480)
    expect(calendar_minutes('2024-01-15')).to eq(600)
    expect(insights_hours).to include(moving: 2.0, places: 8.0, no_data: 734.0)
  end

  it 'keeps visits even when imported or corrected movement overlaps them' do
    reported = track(at(15, 8), at(15, 9))
    segment(reported, at(15, 8), at(15, 9), :cycling, source: 'google_phone_takeout')
    corrected = track(at(15, 10), at(15, 11))
    segment(corrected, at(15, 10), at(15, 11), :walking, source: 'user', confidence_score: 1.0,
                                                         corrected_at: Time.current)
    visit(at(15, 8), at(15, 12))

    expect(summaries(at(15, 0), at(15, 23))['2024-01-15'])
      .to include(time_moving_minutes: 0, time_stationary_minutes: 240)
    expect(insights_hours).to include(moving: 0.0, places: 4.0)
  end

  it 'counts overlapping recordings once on either side of a visit across midnight' do
    track(at(15, 22), at(16, 1))
    track(at(15, 23), at(16, 2))
    visit(at(15, 23, 30), at(16, 0, 30))

    days = summaries(at(15, 0), at(16, 23))
    expect(days.keys).to contain_exactly('2024-01-15', '2024-01-16')
    expect(days.values).to all(include(time_moving_minutes: 90, time_stationary_minutes: 30))
    expect([calendar_minutes('2024-01-15'), calendar_minutes('2024-01-16')]).to eq([120, 120])
    expect(insights_hours).to include(moving: 3.0, places: 1.0)
  end

  it 'ends a day at the next midnight when the clocks change at midnight' do
    user.update!(settings: user.settings.merge('timezone' => 'America/Santiago'))
    santiago = ActiveSupport::TimeZone['America/Santiago']
    # The clocks jump from midnight to 01:00 on 8 September, so that day has 23 hours.
    visit(santiago.local(2024, 9, 7, 12), santiago.local(2024, 9, 9, 12))

    days = summaries(santiago.local(2024, 9, 7), santiago.local(2024, 9, 9, 23))
    calendar = Timeline::MonthSummary.new(user:, month: '2024-09').call[:days]

    expect(days.transform_values { |summary| summary[:time_stationary_minutes] })
      .to eq('2024-09-07' => 720, '2024-09-08' => 1380, '2024-09-09' => 720)
    expect(days.keys.map { |day| calendar[day][:tracked_seconds] / 60 }).to eq([720, 1380, 720])
  end

  it 'keeps each day its own part of visits that overlap past midnight' do
    visit(at(15, 22), at(16, 6))
    visit(at(15, 23), at(16, 1), place: create(:place, user:))

    days = summaries(at(15, 0), at(16, 23))

    expect(days.transform_values { |summary| summary[:time_stationary_minutes] })
      .to eq('2024-01-15' => 120, '2024-01-16' => 360)
    expect([calendar_minutes('2024-01-15'), calendar_minutes('2024-01-16')]).to eq([120, 360])
  end

  it 'does not let a track that only stayed in place take the time of a visit' do
    visit(at(15, 8), at(15, 12))
    track(at(15, 9), at(15, 11)).update_column(:dominant_mode, :stationary)

    expect(summaries(at(15, 0), at(15, 23))['2024-01-15'][:time_stationary_minutes]).to eq(240)
    expect(insights_hours).to include(places: 4.0, moving: 0.0)
  end

  it 'gives the hours at home to Home when a visit elsewhere overlaps them' do
    home_place = create(:place, user:)
    create(:home, user:, place: home_place)
    visit(at(15, 8), at(15, 12), place: home_place)
    visit(at(15, 11), at(15, 14), place: create(:place, user:))

    expect(insights_hours).to include(home: 4.0, places: 2.0)
  end
end
