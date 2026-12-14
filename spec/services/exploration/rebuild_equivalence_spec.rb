# frozen_string_literal: true

require 'rails_helper'

# The rebuild checks visits and measures world land through faster queries.
# These reference queries are the earlier, direct formulas: the published
# result must match them on the same source data.
RSpec.describe 'Exploration rebuild matches the direct formulas' do
  let(:user) { create(:user) }
  let(:dataset) { Exploration::Dataset.create!(version: "same-#{SecureRandom.hex(6)}", completed_at: Time.current) }
  let(:connection) { ApplicationRecord.connection }

  before do
    stub_const('Exploration::Rebuild::BATCH_SIZE', 2)
    allow(Exploration::Geography).to receive_messages(current: dataset, install!: dataset)
    territory('WEST', 'country', 'ST_MakeEnvelope(13.30,52.49,13.35,52.53,4326)',
              land: 'ST_Difference(ST_MakeEnvelope(13.30,52.49,13.35,52.53,4326),' \
                    'ST_MakeEnvelope(13.3195,52.5095,13.3205,52.5105,4326))')
    territory('EAST', 'country', 'ST_MakeEnvelope(13.35,52.49,13.40,52.53,4326)')
    # A disputed area claimed on top of both neighbours: its land must count once.
    territory('DISP', 'country', 'ST_MakeEnvelope(13.37,52.50,13.39,52.52,4326)')
    # Two distant parts whose bounding box contains every point, but whose land contains none.
    territory('WIDE', 'country', 'ST_Collect(ST_MakeEnvelope(10,50,11,55,4326),ST_MakeEnvelope(16,50,17,55,4326))')
    territory('CITY', 'city', 'ST_MakeEnvelope(13.30,52.50,13.33,52.52,4326)')
    territory('PARK', 'park', 'ST_MakeEnvelope(13.00,52.00,13.10,52.10,4326)')
  end

  def territory(code, kind, geometry, land: geometry)
    connection.execute(<<~SQL)
      INSERT INTO exploration_territories(dataset_id,code,name,kind,boundary,land,land_area)
      SELECT #{dataset.id},'#{code}','#{code}','#{kind}',ST_Multi(#{geometry}),l,ST_Area(l::geography)
      FROM (SELECT ST_Multi(#{land}) l) s
    SQL
  end

  def add_point(timestamp, lon, lat, **attrs)
    Point.insert_all!([{ user_id: user.id, timestamp: timestamp, lonlat: "POINT(#{lon} #{lat})",
                         created_at: Time.current, updated_at: Time.current, **attrs }])
  end

  def reference_visits(snapshot)
    connection.select_values(<<~SQL).sort
      SELECT DISTINCT t.id FROM points p JOIN exploration_territories t
        ON t.dataset_id=#{snapshot.dataset_id} AND t.boundary && p.lonlat::geometry
        AND ST_Covers(t.boundary,p.lonlat::geometry)
      WHERE p.user_id=#{user.id} AND p.anomaly IS NOT TRUE
    SQL
  end

  def reference_world_area(snapshot)
    connection.select_value(<<~SQL).to_f
      SELECT COALESCE(SUM(ST_Area(clipped.land::geography)),0)
      FROM exploration_openings o JOIN exploration_cells c ON c.id=o.cell_id
      CROSS JOIN LATERAL (
        SELECT ST_UnaryUnion(ST_Collect(ST_CollectionExtract(ST_Intersection(c.geom,t.land),3))) AS land
        FROM exploration_territories t WHERE t.dataset_id=#{snapshot.dataset_id} AND t.kind='country'
          AND t.land && c.geom AND ST_Intersects(t.land,c.geom)
      ) clipped WHERE o.snapshot_id=#{snapshot.id}
    SQL
  end

  it 'publishes the same visits and world land area' do
    [
      [13.31, 52.515], [13.31, 52.515], [13.31, 52.515], # repeated fixes across batches, in the city
      [13.32, 52.51],                                    # in a lake: visited, but no land opened there
      [13.35, 52.51],                                    # exactly on the WEST/EAST border
      [13.38, 52.51], [13.38, 52.51],                    # disputed land over EAST
      [13.3499, 52.495],                                 # a cell across the border
      [13.395, 52.525]                                   # EAST only
    ].each_with_index { |(lon, lat), i| add_point(100 + i, lon, lat) }
    add_point(200, 13.3, 52.0, anomaly: true) # an anomaly inside PARK must not count as a visit

    Exploration::Rebuild.new(user).call

    snapshot = Exploration::Snapshot.find(Exploration::State.find_by!(user_id: user.id).snapshot_id)
    visited = Exploration::CountryTotal.where(snapshot_id: snapshot.id, visited: true).pluck(:territory_id).sort
    codes = Exploration::Territory.where(id: visited).pluck(:code)
    expect(codes).to contain_exactly('WEST', 'EAST', 'DISP', 'CITY')
    expect(visited).to eq(reference_visits(snapshot))
    expect(snapshot.world_opened_area).to be_positive
    expect(snapshot.world_opened_area).to be_within(1e-6).of(reference_world_area(snapshot))
  end

  it 'measures a cell without a stored coverage row directly' do
    add_point(100, 13.3499, 52.495)
    add_point(101, 13.395, 52.525)
    Exploration::Rebuild.new(user).call
    snapshot = Exploration::Snapshot.find(Exploration::State.find_by!(user_id: user.id).snapshot_id)
    connection.execute("DELETE FROM exploration_cell_coverages WHERE dataset_id=#{dataset.id}")

    expect(Exploration::WorldTotals.opened_area(snapshot)).to be_within(1e-6).of(reference_world_area(snapshot))
  end
end
