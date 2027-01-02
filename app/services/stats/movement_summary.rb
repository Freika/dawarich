# frozen_string_literal: true

module Stats
  class MovementSummary
    ACTIVE_MODES = %w[walking running cycling].freeze
    TRANSIT_MODES = %w[subway train bus].freeze
    DEFAULT_WEIGHT_KG = 70.0
    STEPS_PER_KM = { 'walking' => 1330.0, 'running' => 1050.0 }.freeze
    CO2_KG_PER_KM = {
      'driving' => 0.17,
      'motorcycle' => 0.10,
      'bus' => 0.08,
      'subway' => 0.03,
      'train' => 0.03,
      'flying' => 0.25
    }.freeze
    EARTH_RADIUS_M = 6_371_000.0
    MAX_STEP_DURATION_SEC = 300
    SUBWAY_MIN_GAP_SEC = 45
    SUBWAY_MAX_GAP_SEC = 900
    SUBWAY_MIN_DIST_M = 400.0
    SUBWAY_MAX_DIST_M = 15_000.0

    def initialize(user:, year:, month:, day: nil, weight_kg: DEFAULT_WEIGHT_KG)
      @user = user
      @year = year.to_i
      @month = month.to_i
      @day = day&.to_i
      @weight_kg = weight_kg.to_f.positive? ? weight_kg.to_f : DEFAULT_WEIGHT_KG
    end

    def call
      month_points = fetch_month_points
      available_days = extract_available_days(month_points)
      calendar_totals = compute_calendar_totals(month_points)
      scoped_points = filter_points_for_day(month_points)

      {
        summary: compute_summary(scoped_points),
        available_days: available_days,
        daily_calendar_totals: calendar_totals,
        daily_visits: day ? fetch_daily_visits : []
      }
    end

    private

    attr_reader :user, :year, :month, :day, :weight_kg

    def fetch_month_points
      start_ts = Time.zone.local(year, month, 1).beginning_of_month.to_i
      end_ts = Time.zone.local(year, month, 1).end_of_month.to_i

      user.points
          .where(timestamp: start_ts..end_ts)
          .where(anomaly: [false, nil])
          .order(:timestamp)
          .pluck(
            Arel.sql('ST_Y(lonlat::geometry)'),
            Arel.sql('ST_X(lonlat::geometry)'),
            :timestamp,
            :motion_data,
            :velocity
          )
    end

    def extract_available_days(points)
      points.map { |p| Time.zone.at(p[2].to_i).day }.uniq.sort
    end

    def filter_points_for_day(points)
      return points unless day

      day_start = Time.zone.local(year, month, day).beginning_of_day.to_i
      day_end = Time.zone.local(year, month, day).end_of_day.to_i
      points.select { |p| p[2].to_i.between?(day_start, day_end) }
    end

    def compute_calendar_totals(points)
      totals = Hash.new { |h, k| h[k] = { active_m: 0.0, mobility_m: 0.0 } }

      each_valid_step(points) do |step|
        step_day = Time.zone.at(step[:ts2]).day
        key = ACTIVE_MODES.include?(step[:mode]) ? :active_m : :mobility_m
        totals[step_day][key] += step[:dist_m]
      end

      totals.transform_values do |v|
        {
          active_km: (v[:active_m] / 1000.0).round(1),
          mobility_km: (v[:mobility_m] / 1000.0).round(1)
        }
      end
    end

    def compute_summary(points)
      return nil if points.size < 2

      buckets = Hash.new { |h, k| h[k] = { dist_m: 0.0, dur_sec: 0, segments: 0, cur_trip_m: 0.0, max_trip_m: 0.0 } }
      active_days_dist = Hash.new(0.0)
      prev_mode = nil

      each_valid_step(points) do |step|
        accumulate_step(buckets, active_days_dist, step, prev_mode)
        prev_mode = step[:mode]
      end

      modes = build_mode_entries(buckets)
      return nil if modes.empty?

      assemble_totals(modes, active_days_dist)
    end

    def each_valid_step(points)
      points.each_cons(2) do |(lat1, lon1, ts1, m1, _v1), (lat2, lon2, ts2, m2, v2)|
        next if lat1.nil? || lon1.nil? || lat2.nil? || lon2.nil?

        dt = ts2.to_i - ts1.to_i
        next if dt <= 0

        dist_m = haversine_meters(lat1.to_f, lon1.to_f, lat2.to_f, lon2.to_f)
        next if dist_m < 1.0

        implied_kmh = (dist_m / 1000.0) / (dt / 3600.0)
        next if (dt <= 15 && implied_kmh > 180.0) || implied_kmh > 1000.0

        mode, step_dur = classify_step(m2, m1, dt, dist_m, implied_kmh, v2)
        next if mode == 'stationary'

        yield(mode: mode, dist_m: dist_m, dt: dt, step_dur: step_dur, ts2: ts2.to_i)
      end
    end

    def accumulate_step(buckets, active_days_dist, step, prev_mode)
      mode = step[:mode]
      b = buckets[mode]
      new_segment = (mode != prev_mode) || (step[:dt] > MAX_STEP_DURATION_SEC && mode != 'subway')
      if new_segment
        b[:segments] += 1
        b[:cur_trip_m] = 0.0
      end

      b[:dist_m] += step[:dist_m]
      b[:dur_sec] += step[:step_dur]
      b[:cur_trip_m] += step[:dist_m]
      b[:max_trip_m] = b[:cur_trip_m] if b[:cur_trip_m] > b[:max_trip_m]

      return unless ACTIVE_MODES.include?(mode)

      active_days_dist[Time.zone.at(step[:ts2]).to_date] += step[:dist_m]
    end

    def build_mode_entries(buckets)
      modes = buckets.filter_map { |name, b| format_mode_entry(name, b) }
      total_km = modes.sum { |m| m[:distance_km] }
      total_dur = modes.sum { |m| m[:duration_sec] }

      modes.each do |m|
        m[:distance_pct] = total_km.positive? ? ((m[:distance_km] / total_km) * 100).round : 0
        m[:duration_pct] = total_dur.positive? ? ((m[:duration_sec].to_f / total_dur) * 100).round : 0
      end
      modes.sort_by { |m| [-m[:distance_km], -m[:duration_sec]] }
    end

    def format_mode_entry(name, bucket)
      km = bucket[:dist_m] / 1000.0
      return nil if km < 0.01 && bucket[:dur_sec] < 30

      hours = bucket[:dur_sec].to_f / 3600.0
      avg_kmh = hours.positive? ? (km / hours).round(1) : 0.0

      {
        mode: name,
        category: ACTIVE_MODES.include?(name) ? :active : :mobility,
        sub_category: mode_sub_category(name),
        segments: [bucket[:segments], 1].max,
        duration_sec: bucket[:dur_sec],
        distance_km: km.round(2),
        longest_trip_km: (bucket[:max_trip_m] / 1000.0).round(2),
        avg_kmh: avg_kmh,
        pace: format_pace(name, km, bucket[:dur_sec]),
        calories: estimate_calories(name, hours, avg_kmh),
        steps: STEPS_PER_KM[name] ? (km * STEPS_PER_KM[name]).round : nil,
        co2_kg: CO2_KG_PER_KM[name] ? (km * CO2_KG_PER_KM[name]).round(2) : nil
      }
    end

    def mode_sub_category(name)
      return :active if ACTIVE_MODES.include?(name)
      return :transit if TRANSIT_MODES.include?(name)

      :personal
    end

    def format_pace(name, km, dur_sec)
      return nil unless %w[walking running].include?(name) && km >= 0.05 && dur_sec.positive?

      sec_per_km = (dur_sec.to_f / km).round
      format("%d'%02d\"/km", sec_per_km / 60, sec_per_km % 60)
    end

    def assemble_totals(modes, active_days_dist)
      active_modes = modes.select { |m| m[:category] == :active }
      mobility_modes = modes.select { |m| m[:category] == :mobility }
      transit_modes = mobility_modes.select { |m| m[:sub_category] == :transit }
      personal_modes = mobility_modes.select { |m| m[:sub_category] == :personal }

      total_km = modes.sum { |m| m[:distance_km] }.round(2)
      active_km = active_modes.sum { |m| m[:distance_km] }.round(2)
      mobility_km = mobility_modes.sum { |m| m[:distance_km] }.round(2)
      transit_km = transit_modes.sum { |m| m[:distance_km] }.round(2)

      {
        modes: modes,
        total_km: total_km,
        total_duration_sec: modes.sum { |m| m[:duration_sec] },
        active_km: active_km,
        active_duration_sec: active_modes.sum { |m| m[:duration_sec] },
        active_pct: total_km.positive? ? ((active_km / total_km) * 100).round : 0,
        active_modes: active_modes,
        active_days_count: active_days_dist.count { |_, dm| dm >= 500.0 },
        longest_active_km: active_modes.map { |m| m[:longest_trip_km] }.max || 0.0,
        total_calories: active_modes.sum { |m| m[:calories].to_i },
        total_steps: active_modes.sum { |m| m[:steps].to_i },
        mobility_km: mobility_km,
        mobility_duration_sec: mobility_modes.sum { |m| m[:duration_sec] },
        mobility_pct: total_km.positive? ? ((mobility_km / total_km) * 100).round : 0,
        mobility_modes: mobility_modes,
        transit_km: transit_km,
        personal_km: personal_modes.sum { |m| m[:distance_km] }.round(2),
        transit_share_pct: mobility_km.positive? ? ((transit_km / mobility_km) * 100).round : 0,
        longest_mobility_km: mobility_modes.map { |m| m[:longest_trip_km] }.max || 0.0,
        total_co2_kg: mobility_modes.sum { |m| m[:co2_kg].to_f }.round(2),
        co2_saved_kg: compute_co2_saved(active_km, transit_modes)
      }
    end

    def compute_co2_saved(active_km, transit_modes)
      saved_active = active_km * CO2_KG_PER_KM['driving']
      saved_transit = transit_modes.sum do |m|
        m[:distance_km] * (CO2_KG_PER_KM['driving'] - (CO2_KG_PER_KM[m[:mode]] || 0.03))
      end
      (saved_active + saved_transit).round(2)
    end

    def classify_step(motion_curr, motion_prev, dt, dist_m, implied_kmh, vel_raw)
      return ['flying', [dt, 14_400].min] if dist_m >= 15_000.0 && implied_kmh >= 200.0
      return ['subway', dt] if subway_gap?(dt, dist_m, implied_kmh)

      step_dur = dt <= MAX_STEP_DURATION_SEC ? dt : 0
      speed_kmh = step_dur.positive? ? implied_kmh : (vel_raw.to_f.positive? ? vel_raw.to_f * 3.6 : 0.0)

      return ['train', step_dur] if speed_kmh >= 85.0 && speed_kmh < 200.0 && dist_m >= 500.0

      mode_from_motion(motion_curr, motion_prev, step_dur) || mode_from_speed(speed_kmh, dist_m, step_dur)
    end

    def subway_gap?(dt, dist_m, implied_kmh)
      dt.between?(SUBWAY_MIN_GAP_SEC, SUBWAY_MAX_GAP_SEC) &&
        dist_m.between?(SUBWAY_MIN_DIST_M, SUBWAY_MAX_DIST_M) &&
        implied_kmh.between?(15.0, 75.0)
    end

    def mode_from_motion(motion_curr, motion_prev, step_dur)
      tags = extract_motion_tags(motion_curr)
      tags = extract_motion_tags(motion_prev) if tags.empty?

      return ['driving', step_dur] if tags.include?('automotive')
      return ['running', step_dur] if tags.include?('running')
      return ['cycling', step_dur] if tags.include?('cycling')
      return ['walking', step_dur] if tags.include?('walking')

      nil
    end

    def mode_from_speed(speed_kmh, dist_m, step_dur)
      return ['driving', step_dur] if speed_kmh >= 18.0
      return ['cycling', step_dur] if speed_kmh >= 11.0
      return ['running', step_dur] if speed_kmh >= 7.5
      return ['walking', step_dur] if speed_kmh >= 0.8 || dist_m >= 15.0

      ['stationary', 0]
    end

    def estimate_calories(mode, hours, avg_kmh)
      return nil unless ACTIVE_MODES.include?(mode) && hours.positive?

      met = met_for(mode, avg_kmh)
      (met * weight_kg * hours).round
    end

    def met_for(mode, avg_kmh)
      case mode
      when 'walking'
        if avg_kmh >= 5.5 then 4.3
        elsif avg_kmh >= 4.0 then 3.5
        else 2.8
        end
      when 'running'
        if avg_kmh >= 10.0 then 10.5
        elsif avg_kmh >= 8.0 then 8.3
        else 6.0
        end
      else
        if avg_kmh >= 20.0 then 8.5
        elsif avg_kmh >= 15.0 then 6.8
        else 4.0
        end
      end
    end

    def extract_motion_tags(motion_data)
      return [] unless motion_data.is_a?(Hash)

      Array(motion_data['motion']).map(&:to_s)
    end

    def fetch_daily_visits
      day_start = Time.zone.local(year, month, day).beginning_of_day
      day_end = day_start.end_of_day

      user.visits
          .where(deleted_at: nil)
          .where('started_at <= ? AND ended_at >= ?', day_end, day_start)
          .order(:started_at)
          .map { |v| format_visit(v) }
    end

    def format_visit(visit)
      dur_sec = if visit.ended_at && visit.started_at
                  (visit.ended_at - visit.started_at).to_i
                else
                  visit.duration.to_i * 60
                end
      {
        label: visit.name.presence || visit.location_label.presence || 'Recorded Stop',
        start_str: visit.started_at ? visit.started_at.in_time_zone(Time.zone).strftime('%H:%M') : '--:--',
        end_str: visit.ended_at ? visit.ended_at.in_time_zone(Time.zone).strftime('%H:%M') : '--:--',
        duration_sec: [dur_sec, 0].max
      }
    end

    def haversine_meters(lat1, lon1, lat2, lon2)
      rad = Math::PI / 180.0
      dlat = (lat2 - lat1) * rad
      dlon = (lon2 - lon1) * rad
      a = (Math.sin(dlat / 2.0)**2) +
          (Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * (Math.sin(dlon / 2.0)**2))
      2.0 * EARTH_RADIUS_M * Math.atan2(Math.sqrt(a), Math.sqrt(1.0 - a))
    end
  end
end
