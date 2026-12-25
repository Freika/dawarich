# frozen_string_literal: true

module Points
  class Intake
    SLICE_SIZE = 1_000
    MODES = %i[realtime bulk].freeze

    def self.call(user_id:, payloads:, mode: :realtime, insert_only: false)
      new(user_id, payloads, mode, insert_only:).call
    end

    def initialize(user_id, payloads, mode, insert_only: false)
      raise ArgumentError, "unsupported intake mode: #{mode}" unless MODES.include?(mode)

      @user_id = user_id
      @payloads = payloads
      @mode = mode
      @insert_only = insert_only
    end

    def call
      return [] if usable_payloads.empty?

      upserted = upsert(usable_payloads)
      return [] if upserted.empty?

      bump_points_count(upserted)
      register_arrival(upserted) if mode == :realtime

      upserted
    end

    private

    attr_reader :user_id, :payloads, :mode

    def usable_payloads
      @usable_payloads ||= payloads
                           .compact
                           .reject { |payload| unusable?(payload) }
                           .map { |payload| payload.merge(user_id: user_id) }
                           .uniq { |payload| Point.dedup_key(payload) }
    end

    def unusable?(payload)
      payload[:timestamp].nil? || !Points::Coordinates.valid_lonlat?(payload[:lonlat], exclude_null_island: true)
    end

    def upsert(batch)
      batch.each_slice(SLICE_SIZE).flat_map do |slice|
        dimension_resolver.stamp(slice)

        returning = Arel.sql(Point::UPSERT_RETURNING_COLUMNS)
        Point.archival_safe_upsert_all(slice, insert_only: @insert_only, returning:) || []
      end
    end

    def register_arrival(upserted)
      arrivals = arrival_payloads(upserted)
      timestamps = arrivals.map { |payload| payload[:timestamp].to_i }
      Points::AnomalyFilterJob.perform_later(user_id, timestamps.min, timestamps.max) if timestamps.any?
      recent, historical, matching_ids = track_arrivals(upserted)
      Tracks::RealtimeDebouncer.new(user_id).trigger(incoming_ids: recent, matching_ids:)
      Tracks::BackfillScheduler.new(user_id, timestamps).call(incoming_ids: historical)
      Visits::RealtimeDebouncer.new(user_id).trigger
      Visits::BackfillScheduler.new(user_id, timestamps).call
      Points::LiveBroadcaster.new(user_id, upserted, arrivals).call
      GeofenceEvents::Evaluator.call(user_id:, rows: upserted, payloads: arrivals)
    end

    def track_arrivals(upserted)
      sharing = SharedLink.active.track.exists?(user_id:)
      matching = MapMatching::Provider.enabled?
      return [[], [], []] unless sharing || matching

      cutoff = Tracks::IncrementalGenerator::LOOKBACK_HOURS.hours.ago.to_i
      inserted = upserted.select { |row| row['xmax'].to_s == '0' }
      recent, historical = inserted.partition { |row| row.fetch('timestamp').to_i >= cutoff }
      ids = recent.pluck('id')
      Tracks::MapMatching::LivePoints.record(user_id, ids) if matching
      # Matching eligibility never grants permission to extend a public track.
      [sharing ? ids : [], sharing ? historical.pluck('id') : [], matching ? ids : []]
    end

    def bump_points_count(upserted)
      inserted = upserted.count { |row| row['xmax'].to_i.zero? }

      User.update_counters(user_id, points_count: inserted) if inserted.positive?
    end

    def arrival_payloads(rows)
      return usable_payloads unless @insert_only && rows.size < usable_payloads.size

      inserted = rows.to_set do |row|
        [row['longitude'].to_f, row['latitude'].to_f, row['timestamp'].to_i, user_id]
      end
      usable_payloads.select { |payload| inserted.include?(Point.dedup_key(payload)) }
    end

    def dimension_resolver
      @dimension_resolver ||= Points::DimensionResolver.new
    end
  end
end
