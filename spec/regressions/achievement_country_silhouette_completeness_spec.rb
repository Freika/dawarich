# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Complete country silhouettes on achievement cards' do
  # A mainland and a nearby island in an invented patch of the South Pacific.
  # Some imported territories share their parent country's ISO code, as mapped
  # by FixCountriesWithMissingIsoCodes. They are separate Country rows.
  let(:mainland) do
    'MULTIPOLYGON (((-140 -40, -140 -36, -136 -36, -136 -40, -140 -40)))'
  end
  let(:island) do
    'MULTIPOLYGON (((-135 -39, -135 -38.5, -134.5 -38.5, -134.5 -39, -135 -39)))'
  end

  before do
    Country.delete_all
    DisputedArea.delete_all
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
  end

  %w[US BR FR GB].each do |code|
    it "keeps the mainland of #{code} when another boundary row has the same ISO code" do
      create(:country, name: 'Synthetic mainland', iso_a2: code, iso_a3: 'ZZZ', geom: mainland)
      create(:country, name: 'Synthetic island', iso_a2: code, iso_a3: 'ZZZ', geom: island)

      shape = Achievements::RegionSilhouettes.new(level: :country, codes: [code]).call[code]

      expect(shape).to be_present
      expect(shape[:viewbox].split.map(&:to_f)).to eq([-140.0, 36.0, 5.5, 4.0])
      expect(shape[:path].scan(/M/).size).to eq(2)
    end
  end
end
