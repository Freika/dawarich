# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EnhancedImport::Writers::VisitWriter do
  let(:user) { create(:user) }
  let(:import) { create(:import, user:, source: :polarsteps) }
  let(:place) { create(:place, user:, name: 'Cafe') }
  let(:started_at) { Time.zone.parse('2026-02-01 09:00:00') }

  def extracted(name)
    EnhancedImport::Extracted::Visit.new(
      started_at:, ended_at: started_at + 1.hour, place: nil, name:, confidence: nil, source_label: 'polarsteps'
    )
  end

  it 'lets a visit named after its Place follow later Place renames' do
    visit, = described_class.new(user, import).upsert(extracted('Cafe'), place)
    place.update!(name: 'Corner Cafe')

    expect(visit.reload).to have_attributes(name: nil, location_label: 'Cafe', display_name: 'Corner Cafe')
  end

  it 'keeps a visit name that differs from its Place' do
    visit, = described_class.new(user, import).upsert(extracted('Breakfast'), place)

    expect(visit.reload).to have_attributes(name: 'Breakfast', location_label: 'Cafe')
  end

  describe 'a visit with the same times at another Place' do
    let(:other_place) { create(:place, user:, name: 'Museum') }

    def imported_from(source)
      create(:visit, user:, place: other_place, import_id: create(:import, user:, source:).id,
                     started_at:, ended_at: started_at + 1.hour)
    end

    def created_by(source)
      described_class.new(user, create(:import, user:, source:)).upsert(extracted('Cafe'), place).last
    end

    it 'is the same visit when both came from the same kind of Google file' do
      imported_from(:google_phone_takeout)

      expect(created_by(:google_phone_takeout)).to be(false)
    end

    it 'is another visit when it came from another source or was not imported' do
      imported_from(:swarm)
      create(:visit, user:, place: create(:place, user:), started_at:, ended_at: started_at + 1.hour)

      expect(created_by(:google_phone_takeout)).to be(true)
    end

    it 'is another visit for Polarsteps, where the Place alone decides' do
      imported_from(:polarsteps)

      expect(created_by(:polarsteps)).to be(true)
    end
  end
end
