# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Timeline::VisitCoverage do
  let(:day) { Time.utc(2024, 1, 15) }

  def visit(from, to)
    build_stubbed(:visit, started_at: day + from.minutes, ended_at: day + to.minutes, duration: to - from)
  end

  def minutes(*visits, timezone: 'UTC')
    described_class.minutes_by_day(visits, timezone)
  end

  it 'counts a nested visit once' do
    expect(minutes(visit(0, 10), visit(2, 6))).to eq(Date.new(2024, 1, 15) => 10.0)
  end

  it 'counts the shared part of partly overlapping visits once' do
    expect(minutes(visit(0, 10), visit(5, 20))).to eq(Date.new(2024, 1, 15) => 20.0)
  end

  it 'does not let a short nested visit hide the rest of the long one' do
    expect(minutes(visit(0, 60), visit(5, 10), visit(50, 70))).to eq(Date.new(2024, 1, 15) => 70.0)
  end

  it 'adds up separate and back-to-back visits' do
    expect(minutes(visit(0, 10), visit(10, 20), visit(60, 90))).to eq(Date.new(2024, 1, 15) => 50.0)
  end

  it 'splits the covered time at local midnight' do
    overnight = minutes(visit(22 * 60, 26 * 60), visit(23 * 60, 25 * 60))

    expect(overnight).to eq(Date.new(2024, 1, 15) => 120.0, Date.new(2024, 1, 16) => 120.0)
    expect(minutes(visit(0, 60), timezone: 'America/New_York').keys).to eq([Date.new(2024, 1, 14)])
  end

  it 'is empty without visits' do
    expect(minutes).to be_empty
  end
end
