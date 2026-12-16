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

  it 'counts the visits inside a recognised walk as movement only' do
    segment(track(at(15, 8), at(15, 10)), at(15, 8), at(15, 10), :walking)
    visit(at(15, 8, 30), at(15, 9))
    visit(at(15, 9, 45), at(15, 11))

    expect(summaries(at(15, 0), at(15, 23))['2024-01-15'])
      .to include(time_moving_minutes: 120, time_stationary_minutes: 60)
    expect(calendar_minutes('2024-01-15')).to eq(180)
    expect(insights_hours).to include(moving: 2.0, places: 1.0)
  end

  it 'keeps a visit that an older track runs across' do
    drive = track(at(15, 8), at(15, 18), dominant_mode: :driving)
    segment(drive, at(15, 8), at(15, 9), :driving)
    segment(drive, at(15, 9), at(15, 17), :stationary)
    segment(drive, at(15, 17), at(15, 18), :driving)
    visit(at(15, 9), at(15, 17))

    expect(summaries(at(15, 0), at(15, 23))['2024-01-15'])
      .to include(time_moving_minutes: 120, time_stationary_minutes: 480)
    expect(insights_hours).to include(moving: 2.0, places: 8.0, no_data: 734.0)
  end

  it 'keeps a visit when the movement over it is a guess' do
    unsure = track(at(15, 8), at(15, 12), dominant_mode: :unknown)
    segment(unsure, at(15, 8), at(15, 12), :walking, confidence_score: 0.3)
    visit(at(15, 9), at(15, 11))

    expect(summaries(at(15, 0), at(15, 23))['2024-01-15'])
      .to include(time_moving_minutes: 120, time_stationary_minutes: 120)
    expect(insights_hours).to include(moving: 2.0, places: 2.0)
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
