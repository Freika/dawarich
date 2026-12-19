# frozen_string_literal: true

module Integrations
  # Apply the account quota across batches and schedule processing once for
  # the imported range. Historical fixes must never trigger live sharing.
  class PointImport
    attr_reader :quota_truncated

    def initialize(user, recovering: false)
      @user = user
      @recovering_processing = recovering
    end

    def add(payloads, mode: :bulk)
      accepted = payloads_within_point_limit(payloads)
      rows = Points::Intake.call(
        user_id: @user.id, payloads: accepted.sort_by { |payload| payload[:timestamp] }, mode:
      )
      consume_point_slots(rows)
      record_imported_range(rows) if mode == :bulk
      accepted.length
    end

    # Polling windows overlap to pick up late uploads. Avoid sending a
    # previously seen position through live sharing and geofences again.
    def unseen(payloads)
      existing = existing_point_keys(payloads).to_set
      payloads.reject { |payload| existing.include?(point_key(payload)) }
    end

    def point_limit_reached?
      !@user.entitlements.unlimited_points? && point_slots_remaining.zero?
    end

    def finish
      return unless @imported_range

      Points::AnomalyFilterJob.perform_later(@user.id, *@imported_range)
      Tracks::RealtimeDebouncer.new(@user.id).trigger
      Tracks::BackfillScheduler.new(@user.id, @imported_range).call
      @imported_months.each { |year, month| Stats::CalculatingJob.perform_later(@user.id, year, month) }
      schedule_visit_suggesting
    end

    private

    def record_imported_range(rows)
      relevant_rows = @recovering_processing ? rows : rows.select { |row| row['xmax'].to_i.zero? }
      timestamps = relevant_rows.map { |row| row['timestamp'].to_i }
      return if timestamps.empty?

      imported_months = timestamps.map do |timestamp|
        time = Time.zone.at(timestamp).in_time_zone(@user.timezone_iana)
        [time.year, time.month]
      end
      @imported_months = Array(@imported_months) | imported_months

      bounds = timestamps.minmax
      @imported_range ||= bounds
      @imported_range = [[@imported_range.first, bounds.first].min, [@imported_range.last, bounds.last].max]
    end

    def schedule_visit_suggesting
      return unless @user.safe_settings.visits_suggestions_enabled?

      start_at, end_at = @imported_range.map { |timestamp| Time.zone.at(timestamp) }
      Visits::TimeChunks.new(start_at:, end_at:).call.each do |chunk|
        VisitSuggestingJob.perform_later(user_id: @user.id, start_at: chunk.first, end_at: chunk.last)
      end
    end

    def payloads_within_point_limit(payloads)
      return payloads if @user.entitlements.unlimited_points?

      existing_keys = existing_point_keys(payloads).index_with(true)
      slots = point_slots_remaining

      payloads.select do |payload|
        key = point_key(payload)
        next true if existing_keys[key]

        if slots.positive?
          existing_keys[key] = true
          slots -= 1
          true
        else
          @quota_truncated = true
          false
        end
      end
    end

    def existing_point_keys(payloads)
      timestamps = payloads.map { |payload| payload[:timestamp] }.uniq
      return [] if timestamps.empty?

      Point.where(user_id: @user.id, timestamp: timestamps)
           .pluck(:timestamp, Arel.sql('ST_X(lonlat::geometry)'), Arel.sql('ST_Y(lonlat::geometry)'))
           .map { |timestamp, lon, lat| [lon.to_f, lat.to_f, timestamp.to_i, @user.id] }
    end

    def point_key(payload)
      Point.dedup_key(payload.merge(user_id: @user.id))
    end

    def consume_point_slots(rows)
      return if @user.entitlements.unlimited_points?

      inserted = rows.count { |row| row['xmax'].to_i.zero? }
      @point_slots_remaining = [point_slots_remaining - inserted, 0].max
    end

    def point_slots_remaining
      @point_slots_remaining ||= begin
        points_count = User.where(id: @user.id).pick(:points_count).to_i
        [@user.entitlements.points_limit - points_count, 0].max
      end
    end
  end
end
