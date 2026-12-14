# frozen_string_literal: true

module Exploration
  # Union land before measuring it: disputed/overlapping territories must not
  # count twice. Both totals are prepared by the worker, never on map requests.
  class WorldTotals
    def self.prepare_dataset!(dataset)
      return if dataset.world_land_area

      dataset.with_lock do
        next if dataset.world_land_area

        area = ApplicationRecord.connection.select_value(<<~SQL)
          SELECT COALESCE(ST_Area(ST_UnaryUnion(ST_Collect(land))::geography),0)
          FROM exploration_territories WHERE dataset_id=#{dataset.id} AND kind='country'
        SQL
        dataset.update!(world_land_area: area)
      end
    end

    # A cell's land in each country is already measured once per dataset in
    # exploration_cell_coverages. Only a cell shared by several countries, or not
    # measured yet, is clipped again, so overlapping land still counts once.
    def self.opened_area(snapshot)
      ApplicationRecord.connection.select_value(<<~SQL).to_f
        WITH cells AS MATERIALIZED (
          SELECT o.cell_id, bool_and(v.cell_id IS NOT NULL) AS measured, COUNT(t.id) AS countries,
                 COALESCE(SUM(a.value::float) FILTER (WHERE t.id IS NOT NULL),0) AS area
          FROM exploration_openings o
          LEFT JOIN exploration_cell_coverages v ON v.cell_id=o.cell_id AND v.dataset_id=#{snapshot.dataset_id}
          LEFT JOIN LATERAL jsonb_each_text(v.areas) a ON true
          LEFT JOIN exploration_territories t ON t.id=a.key::bigint AND t.kind='country'
          WHERE o.snapshot_id=#{snapshot.id} GROUP BY o.cell_id
        )
        SELECT COALESCE(SUM(CASE WHEN measured AND countries < 2 THEN area ELSE (
          SELECT ST_Area(ST_UnaryUnion(ST_Collect(ST_CollectionExtract(ST_Intersection(c.geom,t.land),3)))::geography)
          FROM exploration_cells c JOIN exploration_territories t ON t.dataset_id=#{snapshot.dataset_id}
            AND t.kind='country' AND t.land && c.geom AND ST_Intersects(t.land,c.geom)
          WHERE c.id=cells.cell_id
        ) END),0) FROM cells
      SQL
    end
  end
end
