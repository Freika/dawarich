# frozen_string_literal: true

class TripsController < ApplicationController
  include FlashStreamable
  include VideoStudioContext

  # The trips list state (pagination and filters) a trip page carries so its
  # links can return to the same list. Only these keys, and only scalars, so
  # nothing else in the request (host, anchor, ...) reaches a generated URL.
  LIST_STATE_KEYS = %i[page family_page q sort year month country origin].freeze

  before_action :authenticate_user!
  before_action :authenticate_active_user!, only: %i[new create recalculate]
  before_action :set_trip, only: %i[show edit update destroy recalculate export]

  def index
    trips_query = Trips::IndexQuery.new(current_user, params)
    @filters = trips_query.filters
    @has_trips = current_user.trips.exists?
    @can_merge_trips = @has_trips && Trips::Detection::Merge.groups(current_user).any?
    @trip_years = @has_trips ? trips_query.years : []
    @trip_countries = @has_trips ? trips_query.countries : []
    @trips = trips_query.call.with_route_summary
                        .includes(:planned_accommodations, :planned_unplanned_places, planned_days: :planned_stops)
                        .page(params[:page]).per(6)
    @family_trip_links = SharedLink.family_trips_for(current_user).index_by(&:resource_id)
    @family_trips = Trip.with_route_summary.where(id: @family_trip_links.keys)
                        .includes(:planned_accommodations, :planned_unplanned_places, planned_days: :planned_stops)
                        .order(started_at: :desc).page(params[:family_page]).per(6)
  end

  def show
    @photo_sources = @trip.photo_sources
    @distance_unit = current_user.safe_settings.distance_unit
    @timezone = current_user.timezone_iana
    @calendar_dates = Trips::CalendarPage.call(@trip, timezone: @timezone, page: params[:days_page])
    @photos_by_day = @trip.photos_by_day(@timezone)
    @day_notes = @trip.notes.index_by(&:date)
    @day_stats = compute_day_stats
    @trip_plan = @trip.plan_geojson
    @plan_map = @trip_plan if show_plan_map?
    load_video_studio_context

    return if @trip.source_imported? && @trip.started_at > Time.current
    return if @trip.recalculating?
    return unless @trip.calculation_missing?

    Trips::CalculateAllJob.perform_later(@trip.id, @distance_unit)
  end

  def new
    @trip = Trip.new
  end

  def edit; end

  def create
    @trip = current_user.trips.build(trip_params)

    if @trip.save
      redirect_to @trip,
                  notice: I18n.t('controllers.trips.trip_was_successfully_created_data_is_being_calculated_in_the')
    else
      render :new, status: :unprocessable_content
    end
  end

  def update
    if @trip.update(trip_params.merge(user_edited_at: Time.current))
      @trip.adopt!
      redirect_to trip_path(@trip, trip_list_state),
                  notice: I18n.t('controllers.trips.trip_was_successfully_updated'), status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    @trip.destroy_by_user!
    redirect_to trips_url, notice: I18n.t('controllers.trips.trip_was_successfully_destroyed'), status: :see_other
  end

  def recalculate
    affected = current_user.trips
                           .where(id: @trip.id)
                           .where('last_recalculated_at IS NULL OR last_recalculated_at < ?', Trip::RECALCULATE_COOLDOWN.ago)
                           .update_all(last_recalculated_at: Time.current)

    if affected.zero?
      notice = I18n.t('controllers.trips.already_recalculating_this_page_will_update_when_it_s_done')
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: stream_flash(:notice, notice)
        end
        format.html do
          redirect_to trip_path(@trip),
                      notice: notice
        end
      end
      return
    end

    @trip.reload
    Trips::CalculateAllJob.perform_later(@trip.id, current_user.safe_settings.distance_unit)
    Rails.logger.info("trip_recalculate trip_id=#{@trip.id} user_id=#{current_user.id}")

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.replace('trip_recalculate_frame',
                               partial: 'trips/recalculate_button',
                               locals: { trip: @trip }),
          stream_flash(
            :notice,
            I18n.t('controllers.trips.recalculating_the_page_will_update_automatically_when_it_s_ready')
          )
        ]
      end
      format.html do
        redirect_to trip_path(@trip),
                    notice: I18n.t('controllers.trips.recalculating_the_page_will_update_automatically_when_it_s_ready')
      end
    end
  end

  EXPORTABLE_FORMATS = %w[gpx json].freeze

  def export
    file_format = params[:file_format].to_s

    unless EXPORTABLE_FORMATS.include?(file_format)
      redirect_to trip_path(@trip),
                  alert: I18n.t('controllers.trips.unsupported_export_format_choose_gpx_or_geojson'),
                  status: :unprocessable_content
      return
    end

    tz = current_user.timezone_or_utc
    start_date = @trip.started_at.in_time_zone(tz).to_date
    export_name = "trip_#{@trip.name.to_s.parameterize.presence || @trip.id}_#{start_date}.#{file_format}"

    current_user.exports.create!(
      name: export_name,
      status: :created,
      file_format: file_format,
      file_type: :points,
      start_at: @trip.started_at,
      end_at: @trip.ended_at
    )

    redirect_to exports_url,
                notice: I18n.t('controllers.trips.trip_export_initiated_check_the_exports_page_when_it_s')
  rescue StandardError => e
    ExceptionReporter.call(e)
    redirect_to trip_path(@trip),
                alert: I18n.t('controllers.trips.export_failed_to_initiate_please_try_again'),
                status: :unprocessable_content
  end

  private

  def set_trip
    trips = %w[show edit].include?(action_name) ? current_user.trips.with_route_summary : current_user.trips
    @trip = trips.find(params[:id])
  end

  def trip_params
    params.require(:trip).permit(:name, :started_at, :ended_at, :description)
  end

  def trip_list_state
    params.slice(*LIST_STATE_KEYS).permit(*LIST_STATE_KEYS).compact_blank.to_h
  end
  helper_method :trip_list_state

  def show_plan_map?
    return false if @trip.route_present?

    (@trip.source_imported? && @trip.started_at > Time.current) || @day_stats.empty?
  end

  def compute_day_stats
    window = current_user.data_window_start&.to_date
    masker = current_privacy_zone_masker
    cache_key = ['trip_day_stats/v6', @trip.updated_at.to_i, @timezone, window, *@trip.recording_devices_cache_key,
                 masker.fingerprint]

    Rails.cache.fetch(cache_key, expires_in: 1.hour) do
      @trip.day_stats(@timezone, points_scope: masker.mask_points(@trip.plan_scoped_route_points))
    end
  end

  def trip_full_bounds
    return @trip.route_bounds unless current_privacy_zone_masker.any?

    corners = @day_stats.values.filter_map { |stats| stats[:bounds] }.flatten(1)
    return [] if corners.empty?

    lons, lats = corners.transpose
    [[lons.min, lats.min], [lons.max, lats.max]]
  end
  helper_method :trip_full_bounds
end
