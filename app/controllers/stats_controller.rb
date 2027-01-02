# frozen_string_literal: true

class StatsController < ApplicationController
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

  before_action :authenticate_user!
  before_action :authenticate_active_user!, only: %i[update update_all]
  before_action :validate_update_period!, only: :update

  def index
    redirect_to insights_path(year: 'all')
  end

  def show
    redirect_to insights_path(year: params[:year].to_i)
  end

  def month
    @year = params[:year].to_i
    @month = params[:month].to_i
    @stat = current_user.scoped_stats.find_by(year: @year, month: @month)
    @previous_stat = current_user.scoped_stats.find_by(year: @year, month: @month - 1) if @month > 1
    @average_distance_this_year = current_user.scoped_stats.where(year: @year).average(:distance).to_i / 1000
    @sharing_allowed = current_user.full_access?

    days_in_month = Date.new(@year, @month, -1).day
    day_param = params[:day].to_i
    @selected_day = day_param.between?(1, days_in_month) ? day_param : nil

    if params[:weight_kg].present?
      w = params[:weight_kg].to_f.round(1)
      if w.between?(20.0, 250.0)
        new_settings = (current_user.settings || {}).merge('weight_kg' => w)
        current_user.update_column(:settings, new_settings)
      end
    end
    @weight_kg = (current_user.settings&.dig('weight_kg')&.to_f || DEFAULT_WEIGHT_KG).round(1)

    @available_days = fetch_available_days(current_user, @year, @month)
    @daily_calendar_totals = fetch_daily_calendar_totals(current_user, @year, @month)
    @movement_summary = build_movement_summary(current_user, @year, @month, @selected_day, @weight_kg)
    @daily_visits = @selected_day ? fetch_daily_visits(current_user, @year, @month, @selected_day) : []
  end

  def update
    if params[:month] == 'all'
      (1..12).each do |month|
        Stats::CalculatingJob.perform_later(current_user.id, params[:year], month)
      end

      target = I18n.t('controllers.stats.whole_year', year: params[:year])
    else
      Stats::CalculatingJob.perform_later(current_user.id, params[:year], params[:month])

      month = I18n.l(Date.new(params[:year].to_i, params[:month].to_i, 1), format: :month_name)
      target = I18n.t('controllers.stats.month_of_year', month:, year: params[:year])
    end

    redirect_to insights_path(year: params[:year]),
                notice: I18n.t('controllers.stats.stats_for_target_are_being_updated', target: target),
                status: :see_other
  end

  def update_all
    Stats::EnqueueFullRecalculation.new(current_user).call

    redirect_to insights_path(year: 'all'), notice: I18n.t('controllers.stats.stats_are_being_updated'),
                                            status: :see_other
  end

  private

  def validate_update_period!
    return if params[:month] == 'all' || params[:month].to_s.match?(/\A(?:0?[1-9]|1[0-2])\z/)

    redirect_to insights_path,
                alert: I18n.t('controllers.stats.invalid_period'),
                status: :see_other
  end

  def fetch_available_days(user, year, month)
    start_ts = Time.zone.local(year, month, 1).beginning_of_month.to_i
    end_ts = Time.zone.local(year, month, 1).end_of_month.to_i

    timestamps = user.points.where(timestamp: start_ts..end_ts).pluck(:timestamp)
    timestamps.map { |ts| Time.zone.at(ts).day }.uniq.sort
  end

  def fetch_daily_calendar_totals(user, year, month)
    start_ts = Time.zone.local(year, month, 1).beginning_of_month.to_i
    end_ts = Time.zone.local(year, month, 1).end_of_month.to_i

    pts = user.points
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

    totals = Hash.new { |h, k| h[k] = { active_m: 0.0, mobility_m: 0.0 } }
    pts.each_cons(2) do |(lat1, lon1, ts1, m1, _v1), (lat2, lon2, ts2, m2, v2)|
      next if lat1.nil? || lon1.nil? || lat2.nil? || lon2.nil?

      dt = ts2.to_i - ts1.to_i
      next if dt <= 0

      dist_m = haversine_meters(lat1.to_f, lon1.to_f, lat2.to_f, lon2.to_f)
      next if dist_m < 1.0

      implied_kmh = (dist_m / 1000.0) / (dt / 3600.0)
      next if dt <= 15 && implied_kmh > 180.0
      next if implied_kmh > 1000.0

      mode, _dur = classify_step(m2, m1, dt, dist_m, implied_kmh, v2)
      next if mode == 'stationary'

      day = Time.zone.at(ts2.to_i).day
      if ACTIVE_MODES.include?(mode)
        totals[day][:active_m] += dist_m
      else
        totals[day][:mobility_m] += dist_m
      end
    end

    totals.transform_values do |v|
      {
        active_km: (v[:active_m] / 1000.0).round(1),
        mobility_km: (v[:mobility_m] / 1000.0).round(1)
      }
    end
  end

  def fetch_daily_visits(user, year, month, day)
    day_start = Time.zone.local(year, month, day).beginning_of_day
    day_end = day_start.end_of_day

    user.visits
        .where(deleted_at: nil)
        .where('started_at <= ? AND ended_at >= ?', day_end, day_start)
        .order(:started_at)
        .map do |v|
          dur_sec = if v.ended_at && v.started_at
                      (v.ended_at - v.started_at).to_i
                    else
                      v.duration.to_i * 60
                    end
          label = v.name.presence || v.location_label.presence || 'Recorded Stop'
          {
            label: label,
            start_str: v.started_at ? v.started_at.in_time_zone(Time.zone).strftime('%H:%M') : '--:--',
            end_str: v.ended_at ? v.ended_at.in_time_zone(Time.zone).strftime('%H:%M') : '--:--',
            duration_sec: [dur_sec, 0].max
          }
        end
  end

  def build_movement_summary(user, year, month, day = nil, weight_kg = DEFAULT_WEIGHT_KG)
    if day
      range_start = Time.zone.local(year, month, day).beginning_of_day
      range_end = range_start.end_of_day
    else
      range_start = Time.zone.local(year, month, 1).beginning_of_month
      range_end = range_start.end_of_month
    end

    pts = user.points
              .where(timestamp: range_start.to_i..range_end.to_i)
              .where(anomaly: [false, nil])
              .order(:timestamp)
              .pluck(
                Arel.sql('ST_Y(lonlat::geometry)'),
                Arel.sql('ST_X(lonlat::geometry)'),
                :timestamp,
                :motion_data,
                :velocity
              )

    return nil if pts.size < 2

    buckets = Hash.new { |h, k| h[k] = { dist_m: 0.0, dur_sec: 0, segments: 0, cur_trip_m: 0.0, max_trip_m: 0.0 } }
    active_days_dist = Hash.new(0.0)
    prev_mode = nil

    pts.each_cons(2) do |(lat1, lon1, ts1, m1, _v1), (lat2, lon2, ts2, m2, v2)|
      next if lat1.nil? || lon1.nil? || lat2.nil? || lon2.nil?

      dt = ts2.to_i - ts1.to_i
      next if dt <= 0

      dist_m = haversine_meters(lat1.to_f, lon1.to_f, lat2.to_f, lon2.to_f)
      next if dist_m < 1.0

      implied_kmh = (dist_m / 1000.0) / (dt / 3600.0)

      next if dt <= 15 && implied_kmh > 180.0
      next if implied_kmh > 1000.0

      mode, step_dur = classify_step(m2, m1, dt, dist_m, implied_kmh, v2)
      next if mode == 'stationary'

      b = buckets[mode]
      new_segment = (mode != prev_mode) || (dt > MAX_STEP_DURATION_SEC && mode != 'subway')
      if new_segment
        b[:segments] += 1
        b[:cur_trip_m] = 0.0
      end

      b[:dist_m] += dist_m
      b[:dur_sec] += step_dur
      b[:cur_trip_m] += dist_m
      b[:max_trip_m] = b[:cur_trip_m] if b[:cur_trip_m] > b[:max_trip_m]

      if ACTIVE_MODES.include?(mode)
        day_key = Time.zone.at(ts2.to_i).to_date
        active_days_dist[day_key] += dist_m
      end

      prev_mode = mode
    end

    modes = buckets.filter_map do |name, b|
      km = b[:dist_m] / 1000.0
      next if km < 0.01 && b[:dur_sec] < 30

      hours = b[:dur_sec].to_f / 3600.0
      avg_kmh = hours > 0 ? (km / hours).round(1) : 0.0
      pace_str = if %w[walking running].include?(name) && km >= 0.05 && b[:dur_sec] > 0
                   sec_per_km = (b[:dur_sec].to_f / km).round
                   format("%d'%02d\"/km", sec_per_km / 60, sec_per_km % 60)
                 end

      calories = estimate_calories(name, hours, avg_kmh, weight_kg)

      {
        mode: name,
        category: ACTIVE_MODES.include?(name) ? :active : :mobility,
        sub_category: if ACTIVE_MODES.include?(name)
                        :active
                      elsif TRANSIT_MODES.include?(name)
                        :transit
                      else
                        :personal
                      end,
        segments: [b[:segments], 1].max,
        duration_sec: b[:dur_sec],
        distance_km: km.round(2),
        longest_trip_km: (b[:max_trip_m] / 1000.0).round(2),
        avg_kmh: avg_kmh,
        pace: pace_str,
        calories: calories,
        steps: STEPS_PER_KM[name] ? (km * STEPS_PER_KM[name]).round : nil,
        co2_kg: CO2_KG_PER_KM[name] ? (km * CO2_KG_PER_KM[name]).round(2) : nil
      }
    end

    total_km = modes.sum { |m| m[:distance_km] }
    total_dur = modes.sum { |m| m[:duration_sec] }
    modes.each do |m|
      m[:distance_pct] = total_km > 0 ? ((m[:distance_km] / total_km) * 100).round : 0
      m[:duration_pct] = total_dur > 0 ? ((m[:duration_sec].to_f / total_dur) * 100).round : 0
    end
    modes.sort_by! { |m| [-m[:distance_km], -m[:duration_sec]] }

    active_modes = modes.select { |m| m[:category] == :active }
    mobility_modes = modes.select { |m| m[:category] == :mobility }
    transit_modes = mobility_modes.select { |m| m[:sub_category] == :transit }
    personal_modes = mobility_modes.select { |m| m[:sub_category] == :personal }

    active_km = active_modes.sum { |m| m[:distance_km] }.round(2)
    mobility_km = mobility_modes.sum { |m| m[:distance_km] }.round(2)
    transit_km = transit_modes.sum { |m| m[:distance_km] }.round(2)
    personal_km = personal_modes.sum { |m| m[:distance_km] }.round(2)
    total_co2_kg = mobility_modes.sum { |m| m[:co2_kg].to_f }.round(2)

    co2_saved_active = active_km * CO2_KG_PER_KM['driving']
    co2_saved_transit = transit_modes.sum { |m| m[:distance_km] * (CO2_KG_PER_KM['driving'] - (CO2_KG_PER_KM[m[:mode]] || 0.03)) }
    co2_saved_kg = (co2_saved_active + co2_saved_transit).round(2)

    {
      modes: modes,
      total_km: total_km.round(2),
      total_duration_sec: total_dur,
      active_km: active_km,
      active_duration_sec: active_modes.sum { |m| m[:duration_sec] },
      active_pct: total_km > 0 ? ((active_km / total_km) * 100).round : 0,
      active_modes: active_modes,
      active_days_count: active_days_dist.count { |_, dm| dm >= 500.0 },
      longest_active_km: (active_modes.map { |m| m[:longest_trip_km] }.max || 0.0),
      total_calories: active_modes.sum { |m| m[:calories].to_i },
      total_steps: active_modes.sum { |m| m[:steps].to_i },
      mobility_km: mobility_km,
      mobility_duration_sec: mobility_modes.sum { |m| m[:duration_sec] },
      mobility_pct: total_km > 0 ? ((mobility_km / total_km) * 100).round : 0,
      mobility_modes: mobility_modes,
      transit_km: transit_km,
      personal_km: personal_km,
      transit_share_pct: mobility_km > 0 ? ((transit_km / mobility_km) * 100).round : 0,
      longest_mobility_km: (mobility_modes.map { |m| m[:longest_trip_km] }.max || 0.0),
      total_co2_kg: total_co2_kg,
      co2_saved_kg: co2_saved_kg
    }
  end

  def classify_step(motion_curr, motion_prev, dt, dist_m, implied_kmh, vel_raw)
    return ['flying', [dt, 14_400].min] if dist_m >= 15_000.0 && implied_kmh >= 200.0

    if dt >= SUBWAY_MIN_GAP_SEC && dt <= SUBWAY_MAX_GAP_SEC &&
       dist_m >= SUBWAY_MIN_DIST_M && dist_m <= SUBWAY_MAX_DIST_M &&
       implied_kmh >= 15.0 && implied_kmh <= 75.0
      return ['subway', dt]
    end

    step_dur = dt <= MAX_STEP_DURATION_SEC ? dt : 0
    speed_kmh = step_dur > 0 ? implied_kmh : (vel_raw.to_f > 0 ? vel_raw.to_f * 3.6 : 0.0)

    return ['train', step_dur] if speed_kmh >= 85.0 && speed_kmh < 200.0 && dist_m >= 500.0

    tags = extract_motion_tags(motion_curr)
    tags = extract_motion_tags(motion_prev) if tags.empty?

    return ['driving', step_dur] if tags.include?('automotive')
    return ['running', step_dur] if tags.include?('running')
    return ['cycling', step_dur] if tags.include?('cycling')
    return ['walking', step_dur] if tags.include?('walking')

    return ['driving', step_dur] if speed_kmh >= 18.0
    return ['cycling', step_dur] if speed_kmh >= 11.0
    return ['running', step_dur] if speed_kmh >= 7.5
    return ['walking', step_dur] if speed_kmh >= 0.8 || dist_m >= 15.0

    ['stationary', 0]
  end

  def estimate_calories(mode, hours, avg_kmh, weight_kg)
    return nil unless ACTIVE_MODES.include?(mode) && hours > 0

    met = case mode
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
          when 'cycling'
            if avg_kmh >= 20.0 then 8.5
            elsif avg_kmh >= 15.0 then 6.8
            else 4.0
            end
          end

    (met * weight_kg * hours).round
  end

  def extract_motion_tags(motion_data)
    return [] unless motion_data.is_a?(Hash)

    Array(motion_data['motion']).map(&:to_s)
  end

  def haversine_meters(lat1, lon1, lat2, lon2)
    rad = Math::PI / 180.0
    dlat = (lat2 - lat1) * rad
    dlon = (lon2 - lon1) * rad
    a = Math.sin(dlat / 2.0)**2 +
        Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * Math.sin(dlon / 2.0)**2
    2.0 * EARTH_RADIUS_M * Math.atan2(Math.sqrt(a), Math.sqrt(1.0 - a))
  end
end
