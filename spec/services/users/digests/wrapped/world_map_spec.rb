# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::Wrapped::WorldMap do
  before do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    create(:country, iso_a2: 'DE', iso_a3: 'DEU', name: 'Germany',
                     geom: 'MULTIPOLYGON (((6 47, 15 47, 15 55, 6 55, 6 47)))')
  end

  it 'returns an SVG path per country with latitude flipped for screen space' do
    path = described_class.paths['DE']

    expect(path).to start_with('M')
    expect(path).to include('-55')
  end

  it 'merges every part of a country that is stored in several rows' do
    create(:country, iso_a2: 'DE', iso_a3: 'DEU', name: 'Germany',
                     geom: 'MULTIPOLYGON (((100 10, 110 10, 110 20, 100 20, 100 10)))')

    expect(described_class.paths['DE'].scan('M').size).to eq(2)
  end

  it 'drops parts outside the visible band' do
    create(:country, iso_a2: 'AQ', iso_a3: 'ATA', name: 'Antarctica',
                     geom: 'MULTIPOLYGON (((-50 -80, 50 -80, 50 -70, -50 -70, -50 -80)))')

    expect(described_class.paths).not_to have_key('AQ')
  end

  it 'leaves out territories without an ISO code' do
    create(:country, iso_a2: '-99', iso_a3: '-99', name: 'Kosovo',
                     geom: 'MULTIPOLYGON (((20 42, 21 42, 21 43, 20 43, 20 42)))')

    expect(described_class.paths).not_to have_key('-99')
  end

  it 'reports a failing query and returns no paths without caching the failure' do
    allow(ExceptionReporter).to receive(:call)
    allow(ApplicationRecord.connection).to receive(:select_rows)
      .and_raise(ActiveRecord::StatementInvalid, 'TopologyException')

    expect(described_class.paths).to eq({})
    expect(ExceptionReporter).to have_received(:call).with(an_instance_of(ActiveRecord::StatementInvalid), anything)

    allow(ApplicationRecord.connection).to receive(:select_rows).and_call_original
    expect(described_class.paths).to have_key('DE')
  end

  it 'queries the database only once' do
    expect(ApplicationRecord.connection).to receive(:select_rows).once.and_call_original

    2.times { described_class.paths }
  end
end
