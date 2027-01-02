# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Stats::MovementSummary do
  let(:user) { create(:user) }
  let(:year) { 2027 }
  let(:month) { 1 }

  def build_point(lat:, lon:, at:, motion: nil, velocity: nil)
    create(
      :point,
      user: user,
      lonlat: "POINT(#{lon} #{lat})",
      timestamp: at.to_i,
      motion_data: motion ? { 'motion' => Array(motion) } : {},
      velocity: velocity
    )
  end

  describe '#call' do
    context 'when there are no points in the month' do
      it 'returns nil summary and empty collections' do
        result = described_class.new(user: user, year: year, month: month).call

        expect(result[:summary]).to be_nil
        expect(result[:available_days]).to eq([])
        expect(result[:daily_calendar_totals]).to eq({})
        expect(result[:daily_visits]).to eq([])
      end
    end

    context 'when walking and driving points are recorded' do
      let(:base_time) { Time.zone.local(year, month, 1, 10, 0, 0) }

      before do
        # ~555m walk over 6 minutes (~5.5 km/h)
        build_point(lat: 37.5000, lon: 127.0000, at: base_time, motion: ['walking'])
        build_point(lat: 37.5025, lon: 127.0000, at: base_time + 3.minutes, motion: ['walking'])
        build_point(lat: 37.5050, lon: 127.0000, at: base_time + 6.minutes, motion: ['walking'])

        # ~2.22km drive over 4 minutes (~33 km/h)
        build_point(lat: 37.5150, lon: 127.0000, at: base_time + 20.minutes, motion: ['automotive'])
        build_point(lat: 37.5250, lon: 127.0000, at: base_time + 22.minutes, motion: ['automotive'])
        build_point(lat: 37.5350, lon: 127.0000, at: base_time + 24.minutes, motion: ['automotive'])
      end

      it 'splits active and mobility modes and computes MET calories using weight_kg' do
        result70 = described_class.new(user: user, year: year, month: month, weight_kg: 70.0).call
        result80 = described_class.new(user: user, year: year, month: month, weight_kg: 80.0).call

        summary = result70[:summary]
        expect(summary[:active_km]).to be > 0.5
        expect(summary[:mobility_km]).to be > 2.0
        expect(summary[:personal_km]).to eq(summary[:mobility_km])
        expect(summary[:total_calories]).to be_positive
        expect(result80[:summary][:total_calories]).to be > summary[:total_calories]
        expect(result70[:available_days]).to eq([1])
        expect(result70[:daily_calendar_totals][1][:active_km]).to be_positive
      end

      it 'ignores short GPS teleport spikes so they are not counted as flights' do
        # 2-second 300m jump (~540 km/h) -> should be ignored
        build_point(lat: 37.5377, lon: 127.0000, at: base_time + 24.minutes + 2.seconds, motion: [])

        result = described_class.new(user: user, year: year, month: month).call
        mode_names = result[:summary][:modes].map { |m| m[:mode] }

        expect(mode_names).not_to include('flying')
      end
    end

    context 'when filtering to a specific day' do
      before do
        day1 = Time.zone.local(year, month, 1, 9, 0, 0)
        day2 = Time.zone.local(year, month, 2, 9, 0, 0)

        build_point(lat: 37.5000, lon: 127.0000, at: day1, motion: ['walking'])
        build_point(lat: 37.5050, lon: 127.0000, at: day1 + 5.minutes, motion: ['walking'])

        build_point(lat: 37.5000, lon: 127.0000, at: day2, motion: ['automotive'])
        build_point(lat: 37.5200, lon: 127.0000, at: day2 + 4.minutes, motion: ['automotive'])
      end

      it 'returns only that day summary while preserving all available_days for the calendar' do
        result = described_class.new(user: user, year: year, month: month, day: 1).call

        expect(result[:available_days]).to eq([1, 2])
        expect(result[:summary][:active_modes].map { |m| m[:mode] }).to eq(['walking'])
        expect(result[:summary][:mobility_modes]).to be_empty
      end
    end
  end
end
