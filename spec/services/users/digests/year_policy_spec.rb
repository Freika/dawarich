# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::YearPolicy do
  let(:user) { create(:user) }

  before do
    create(:stat, user: user, year: 2026, month: 3)
    create(:stat, user: user, year: 2024, month: 1)
  end

  describe '.generatable?' do
    it 'rejects the current year before December' do
      expect(described_class.generatable?(2026, user: user, now: Time.utc(2026, 11, 30, 23))).to be(false)
    end

    it 'accepts the current year from December 1' do
      expect(described_class.generatable?(2026, user: user, now: Time.utc(2026, 12, 1, 0))).to be(true)
    end

    it 'never accepts a future year' do
      expect(described_class.generatable?(2027, user: user, now: Time.utc(2026, 12, 15))).to be(false)
    end

    it 'accepts a past year with stats' do
      expect(described_class.generatable?(2024, user: user, now: Time.utc(2026, 6, 15))).to be(true)
    end

    it 'rejects a year without stats' do
      expect(described_class.generatable?(2023, user: user, now: Time.utc(2026, 6, 15))).to be(false)
    end

    it 'rejects years before 1970' do
      create(:stat, user: user, year: 1969, month: 1)

      expect(described_class.generatable?(1969, user: user, now: Time.utc(2026, 6, 15))).to be(false)
    end

    it 'uses the user timezone to decide when December starts' do
      user.settings = user.settings.merge('timezone' => 'Pacific/Auckland')
      user.save!

      expect(described_class.generatable?(2026, user: user, now: Time.utc(2026, 11, 30, 12))).to be(true)
    end
  end

  describe '.generatable_years' do
    before { create(:users_digest, user: user, year: 2024) }

    it 'lists tracked years in descending order, excluding the current year before December' do
      create(:stat, user: user, year: 2025, month: 1)

      expect(described_class.generatable_years(user, now: Time.utc(2026, 6, 15))).to eq([2025])
    end

    it 'keeps the current year in December and excludes past years that already have a digest' do
      create(:stat, user: user, year: 2025, month: 1)

      expect(described_class.generatable_years(user, now: Time.utc(2026, 12, 5))).to eq([2026, 2025])
    end

    it 'offers a year again when its generation stalled, but not while it is still calculating' do
      create(:stat, user: user, year: 2025, month: 1)
      create(:stat, user: user, year: 2023, month: 1)
      create(:users_digest, user: user, year: 2025, generation_status: :calculating, updated_at: 7.hours.ago)
      create(:users_digest, user: user, year: 2023, generation_status: :calculating)

      expect(described_class.generatable_years(user, now: Time.utc(2026, 6, 15))).to eq([2025])
    end

    it 'keeps the current year in December even when its digest already exists' do
      create(:users_digest, user: user, year: 2026)

      expect(described_class.generatable_years(user, now: Time.utc(2026, 12, 5))).to eq([2026])
    end
  end
end
