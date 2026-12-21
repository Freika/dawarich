# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Achievements::ObservationHistory do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:boundary) { Time.utc(2026, 6, 1) }
  let(:masker) { Maps::PrivacyZoneMasker.none }

  before do
    travel_to(boundary + 1.day)
    allow(Achievements::LocationTimezone).to receive(:call).and_return('Europe/Berlin')
  end

  def record(start, minutes, device: 'phone', lon: 13.35)
    Point.insert_all!((0..minutes).map do |minute|
      { user_id: user.id, timestamp: start.to_i + minute * 60, lonlat: "POINT(#{lon} 52.51)",
        tracker_id: device, created_at: Time.current, updated_at: Time.current }
    end)
  end

  def history(mask: masker)
    observer = described_class.new(user, dataset: nil, masker: mask, privacy_fingerprint: mask.fingerprint)
    observer.call.tap { observer.save_checkpoint }
  end

  def full(mask: masker)
    Achievements::ObservedTime.new(user, privacy_zone_masker: mask).call
  end

  it 'resumes across the UTC boundary, unions devices, and never rereads the old history on an append' do
    record(boundary - 1.year, 3)
    record(boundary - 6.minutes, 5)
    record(boundary - 4.minutes, 4, device: 'watch', lon: 13.36)
    history
    record(boundary, 6)
    expected = full
    expect(expected.fetch('north')['at']).to eq((boundary + 4.minutes).iso8601)

    allow(Exploration::FlightEvidence).to receive(:prepare!).and_call_original
    expect(history).to eq([expected, expected])
    expect(Exploration::FlightEvidence).to have_received(:prepare!)
      .with(user, from: boundary - 10.minutes, to: Time.current).once
  end

  it 'keeps separate private and public intervals and invalidates them on a privacy change' do
    record(boundary - 1.year, 12)
    history
    circle = Maps::PrivacyZoneMasker::Circle.new(lon: 13.35, lat: 52.51, radius: 1000)
    mask = Maps::PrivacyZoneMasker.new(user, circles: [circle])
    expect(history(mask:)).to eq([full, {}])
    record(boundary + 1.hour, 3, lon: 15)
    expect(history(mask:)).to eq([full, full(mask:)])
    expect(history).to eq([full, full])
  end

  it 'can extend a weaker local day without joining it to the previous day' do
    record(boundary - 2.hours - 8.minutes, 8)
    record(boundary - 5.minutes, 4)
    expect(history.first.fetch('north')['seconds']).to eq(480)
    record(boundary, 6)
    expect(history.first).to eq(full)
    expect(history.first.fetch('north')['at']).to eq((boundary + 5.minutes).iso8601)
  end

  it 'reuses history after geocoding but detects a subsequent edit in the same month' do
    record(boundary - 1.year, 12)
    history
    user.points.update_all(city: 'Berlin', reverse_geocoded_at: Time.current)
    record(boundary + 1.hour, 3)
    expected = full
    allow(Exploration::FlightEvidence).to receive(:prepare!).and_call_original
    expect(history.first).to eq(expected)
    expect(Exploration::FlightEvidence).to have_received(:prepare!).once
    user.points.where(timestamp: ...boundary.to_i).update_all(anomaly: true)
    expect(history.first.fetch('north')['seconds']).to eq(180)
  end

  it 'recomputes old days under new timezone rules' do
    record(boundary - 1.year - 5.minutes, 10)
    expect(history.first.fetch('north')['seconds']).to eq(600)
    allow(Achievements::LocationTimezone).to receive_messages(version: 'new', call: 'UTC')
    expect(history.first.fetch('north')['seconds']).to eq(300)
  end

  it 'invalidates historical observations after late imports, edits and deletes' do
    record(boundary - 1.year, 3)
    history
    record(boundary - 2.years, 12)
    expect(history.first).to eq(full)
    user.points.where(timestamp: ...(boundary - 1.year).to_i).update_all(anomaly: true)
    expect(history.first).to eq(full)
    user.points.where(anomaly: [false, nil]).delete_all
    expect(history.first).to eq({})
  end

  it 'invalidates flight evidence on a historical manual correction' do
    start = boundary - 1.year
    record(start, 15)
    track = create(:track, user:, start_at: start, end_at: start + 15.minutes)
    user.points.update_all(track_id: track.id)
    expect(history.first).not_to be_empty
    create(:track_segment, :flying, track:, start_at: start, end_at: track.end_at, corrected_at: Time.current)
    expect(history.first).to eq({})
  end

  it 'keeps a track crossing the month boundary in the live part of the calculation' do
    record(boundary - 1.year, 2)
    record(boundary - 6.minutes, 12)
    track = create(:track, user:, start_at: boundary - 6.minutes, end_at: boundary + 6.minutes)
    user.points.where(timestamp: track.start_at.to_i..).update_all(track_id: track.id)
    history
    create(:track_segment, :flying, track:, start_at: track.start_at, end_at: track.end_at, corrected_at: Time.current)
    expect(history.first).to eq(full)
    expect(history.first.fetch('north')['seconds']).to eq(120)
  end

  it 'advances the checkpoint without starting over at the next month and recovers from eviction' do
    record(boundary - 1.year, 2)
    record(boundary + 1.hour, 6)
    history
    travel_to(boundary.next_month + 1.day)
    record(boundary.next_month, 9)
    expected = full
    allow(Exploration::FlightEvidence).to receive(:prepare!).and_call_original
    expect(history.first).to eq(expected)
    expect(Exploration::FlightEvidence).not_to have_received(:prepare!)
      .with(user, from: boundary - 1.year, to: anything)
    Rails.cache.clear
    expect(history.first).to eq(expected)
  end
end
