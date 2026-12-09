# frozen_string_literal: true

module Users
  module Digests
    module Wrapped
      module WorldMap
        VIEWBOX = '-180 -84 360 142'
        CACHE_KEY = 'wrapped/world_map/v1'
        UNKNOWN_ISO_A2 = '-99'
        QUERY = <<~SQL.squish
          SELECT iso_a2, string_agg(path, ' ')
          FROM (
            SELECT iso_a2,
                   ST_AsSVG(
                     ST_CollectionExtract(
                       ST_Intersection(ST_SimplifyPreserveTopology(ST_MakeValid(geom), 0.15),
                                       ST_MakeEnvelope(-180, -58, 180, 84, 4326)),
                       3
                     ),
                     0, 2
                   ) AS path
            FROM countries
            WHERE geom IS NOT NULL AND iso_a2 <> '#{UNKNOWN_ISO_A2}'
          ) parts
          WHERE path <> ''
          GROUP BY iso_a2
        SQL

        # Splits a country into its main outline and the rest, so a visited country lights up where
        # people go rather than across every overseas territory (France without French Guiana).
        def self.split_main(path)
          outlines = path.split(/(?=M)/)
          main = outlines.max_by(&:length)
          [main.strip, (outlines - [main]).join(' ').strip]
        end

        def self.paths
          Rails.cache.fetch(CACHE_KEY, expires_in: 1.week, skip_nil: true) do
            ApplicationRecord.connection.select_rows(QUERY).to_h.presence
          end || {}
        rescue ActiveRecord::StatementInvalid => e
          ExceptionReporter.call(e, 'Wrapped world map query failed')
          {}
        end
      end
    end
  end
end
