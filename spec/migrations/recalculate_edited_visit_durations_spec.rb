# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261214150000_recalculate_edited_visit_durations')

RSpec.describe RecalculateEditedVisitDurations do
  let(:started_at) { Time.zone.parse('2026-01-15 08:00') }

  def visit_with(duration:, ended_at:)
    create(:visit, started_at:, ended_at: started_at + 120.minutes, duration: 120).tap do |visit|
      visit.update_columns(ended_at:, duration:)
    end
  end

  it 'gives an edited visit the minutes between its times and keeps a one-minute rounding' do
    edited = visit_with(duration: 120, ended_at: started_at + 661.minutes + 30.seconds)
    rounded = visit_with(duration: 91, ended_at: started_at + 90.minutes + 40.seconds)
    correct = visit_with(duration: 45, ended_at: started_at + 45.minutes)

    described_class.new.up

    expect(edited.reload.duration).to eq(661)
    expect(rounded.reload.duration).to eq(91)
    expect(correct.reload.duration).to eq(45)
  end

  it 'changes nothing on a second run' do
    edited = visit_with(duration: 120, ended_at: started_at + 300.minutes)
    described_class.new.up

    expect { described_class.new.up }.not_to(change { edited.reload.duration })
  end
end
