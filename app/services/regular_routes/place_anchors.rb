# frozen_string_literal: true

module RegularRoutes
  # Visit detection can split one location into several places a few dozen
  # meters apart (home and the entrance next door). Each place is mapped to the
  # most visited place within RADIUS_METERS of it, so trips from either end at
  # the same anchor and a hop between them is no trip at all.
  #
  # Not transitive on purpose: clustering by radius chains a dense city into
  # one anchor kilometers wide.
  class PlaceAnchors
    RADIUS_METERS = 150

    # visit_counts: { place_id => number of stays in the window }
    def initialize(visit_counts)
      @visit_counts = visit_counts
    end

    def call
      return {} if visit_counts.empty?

      ActiveRecord::Base.connection.select_rows(sql).to_h
    end

    private

    attr_reader :visit_counts

    def sql
      rows = visit_counts.map { |place_id, count| "(#{Integer(place_id)}, #{Integer(count)})" }.join(', ')
      <<~SQL.squish
        WITH used(id, visits) AS (VALUES #{rows})
        SELECT used.id, COALESCE((
          SELECT other.id FROM used other JOIN places other_place ON other_place.id = other.id
          WHERE ST_DWithin(other_place.lonlat, place.lonlat, #{RADIUS_METERS})
          ORDER BY other.visits DESC, other.id LIMIT 1
        ), used.id)
        FROM used JOIN places place ON place.id = used.id
      SQL
    end
  end
end
