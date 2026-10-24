# frozen_string_literal: true

module Users
  module Digests
    module Wrapped
      module WorldMap
        VIEWBOX = '-180 -84 360 142'
        CACHE_KEY = 'wrapped/world_map/v1'
        QUERY = <<~SQL.squish
          SELECT iso_a2, string_agg(path, ' ')
          FROM (
            SELECT iso_a2,
                   ST_AsSVG(
                     ST_CollectionExtract(
                       ST_Intersection(ST_SimplifyPreserveTopology(geom, 0.15),
                                       ST_MakeEnvelope(-180, -58, 180, 84, 4326)),
                       3
                     ),
                     0, 2
                   ) AS path
            FROM countries
            WHERE geom IS NOT NULL
          ) parts
          WHERE path <> ''
          GROUP BY iso_a2
        SQL

        def self.paths
          Rails.cache.fetch(CACHE_KEY, expires_in: 1.week, skip_nil: true) do
            ApplicationRecord.connection.select_rows(QUERY).to_h.presence
          end || {}
        end
      end
    end
  end
end
