# frozen_string_literal: true

module Exploration
  class Rebuild
    BATCH_SIZE = 2_000

    def initialize(user)
      @user = user
    end

    def call
      State.with_advisory_lock("exploration-user-#{@user.id}", timeout_seconds: 0) do
        @state = State.find_or_create_by!(user_id: @user.id)
        @state.update_column(:activated_at, Time.current) unless @state.activated_at
        @dataset = Geography.current || Geography.install!
        current = Snapshot.find_by(id: @state.snapshot_id)
        if @state.published_revision == @state.revision && current&.dataset_id == @dataset.id &&
           !current.world_opened_area.nil?
          next
        end

        WorldTotals.prepare_dataset!(@dataset)
        @snapshot = Snapshot.create!(user_id: @user.id, dataset_id: @dataset.id, revision: @state.revision)
        FlightEvidence.anchor!(@user)
        SourceSnapshot.call do
          @revision = State.where(id: @state.id).pick(:revision)
          @snapshot.update_column(:revision, @revision)
          FlightEvidence.prepare!(@user)
          collect_openings
        end
        Opening.where(snapshot_id: @snapshot.id).in_batches(of: BATCH_SIZE) do |batch|
          Coverage.ensure!(batch.pluck(:cell_id), @dataset)
        end
        ApplicationRecord.transaction do
          summarize
          @snapshot.update!(world_opened_area: WorldTotals.opened_area(@snapshot))
        end
        publish
      ensure
        @state&.update_columns(requested_at: nil)
      end
    rescue StandardError
      @state&.update_columns(requested_at: nil, failed_at: Time.current)
      @snapshot&.destroy! unless @state&.reload&.snapshot_id == @snapshot&.id
      raise
    end

    private

    def connection = ApplicationRecord.connection

    def collect_openings
      connection.execute('DROP TABLE IF EXISTS pg_temp.exploration_visit_points')
      connection.execute('CREATE TEMP TABLE exploration_visit_points(geom geometry PRIMARY KEY) ON COMMIT DROP')
      relation = FlightEvidence.qualifying(@user.points.complete.not_anomaly)
                               .where('timestamp <= ?', Time.current.to_i).reorder(:id)
      last_id = 0
      loop do
        rows = relation.where('points.id > ?', last_id).limit(BATCH_SIZE).pluck(
          :id, :timestamp, Arel.sql('ST_Y(lonlat::geometry)'), Arel.sql('ST_X(lonlat::geometry)')
        )
        break if rows.empty?

        last_id = rows.last.first
        valid = rows.select { |_, _, lat, lon| lat&.between?(-90, 90) && lon&.between?(-180, 180) }
        openings = valid.group_by { |_, _, lat, lon| CellGeometry.id(lat, lon) }.map do |cell_id, evidence|
          id, timestamp = evidence.min_by { |row| [row[1], row[0]] }
          { snapshot_id: @snapshot.id, cell_id: cell_id, first_timestamp: timestamp, point_id: id }
        end
        next if openings.empty?

        Opening.upsert_all(openings, unique_by: %i[snapshot_id cell_id], on_duplicate: Arel.sql(<<~SQL.squish))
          point_id = CASE WHEN (EXCLUDED.first_timestamp,EXCLUDED.point_id) < (exploration_openings.first_timestamp,exploration_openings.point_id)
            THEN EXCLUDED.point_id ELSE exploration_openings.point_id END,
          first_timestamp = LEAST(exploration_openings.first_timestamp,EXCLUDED.first_timestamp)
        SQL
        remember_coordinates(valid.map(&:first))
      end
      record_visits
    end

    def remember_coordinates(point_ids)
      connection.execute(<<~SQL)
        INSERT INTO exploration_visit_points
        SELECT DISTINCT lonlat::geometry FROM points WHERE id IN (#{point_ids.join(',')}) AND user_id=#{@user.id}
        ON CONFLICT DO NOTHING
      SQL
    end

    # Each territory is tested once against the distinct coordinates and stops at
    # the first one it covers. With the territory on the outer side, PostGIS
    # prepares a large boundary once instead of re-reading it for every point.
    def record_visits
      connection.execute('CREATE INDEX ON exploration_visit_points USING gist(geom)')
      connection.execute('ANALYZE exploration_visit_points')
      connection.execute(<<~SQL)
        INSERT INTO exploration_country_totals(snapshot_id,territory_id,visited,opened_area)
        SELECT #{@snapshot.id},t.id,true,0 FROM exploration_territories t
        CROSS JOIN LATERAL (
          SELECT 1 FROM exploration_visit_points v WHERE t.boundary && v.geom AND ST_Covers(t.boundary,v.geom) LIMIT 1
        ) covered
        WHERE t.dataset_id=#{@dataset.id}
      SQL
    end

    def summarize
      connection.execute(<<~SQL)
        INSERT INTO exploration_country_totals(snapshot_id,territory_id,opened_area,visited)
        SELECT #{@snapshot.id},a.key::bigint,SUM(a.value::float),false
        FROM exploration_openings o JOIN exploration_cell_coverages c
          ON c.cell_id=o.cell_id AND c.dataset_id=#{@dataset.id}
        CROSS JOIN LATERAL jsonb_each_text(c.areas) a WHERE o.snapshot_id=#{@snapshot.id}
        GROUP BY a.key
        ON CONFLICT(snapshot_id,territory_id) DO UPDATE SET opened_area=EXCLUDED.opened_area
      SQL
    end

    def publish
      ApplicationRecord.transaction do
        mark_city_cards_stale
        @state.with_lock do
          if Geography.current&.id == @dataset.id
            @snapshot.update!(completed_at: Time.current)
            @state.update!(snapshot_id: @snapshot.id, published_revision: @revision, failed_at: nil)
          else
            @snapshot.destroy!
          end
        end
      end
      # Preserve previous snapshots for in-flight paginated readers.
      Snapshot.where(user_id: @user.id).where.not(id: @state.snapshot_id)
              .where.not(id: @user.achievement_collectibles.where(series: 'city', revoked_at: nil)
                                 .pluck(Arel.sql("(data->>'snapshot_id')::bigint")))
              .where('created_at < ?', 2.hours.ago).delete_all
    end

    # City cards are measured on the published snapshot, so a newer one makes them
    # stale. Committed with the publish, and locked before the exploration state,
    # in the order point writes lock both states.
    def mark_city_cards_stale
      return unless @user.achievement_city_selections.exists?

      Achievements::CollectionState.where(user_id: @user.id)
                                   .update_all('revision = revision + 1, updated_at = CURRENT_TIMESTAMP')
    end
  end
end
