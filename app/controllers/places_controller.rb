# frozen_string_literal: true

class PlacesController < ApplicationController
  include FlashStreamable
  include PlaceBulkActions

  MERGE_CANDIDATE_LIMIT = 20
  MERGE_NEARBY_RADIUS_KM = 5

  before_action :authenticate_user!
  before_action :set_place, only: %i[edit confirm destroy update merge]

  helper_method :place_list_params

  def index
    @tags = current_user.tags.ordered
    if params[:view] == 'duplicates'
      groups = Places::PossibleDuplicates.new(user: current_user).call
      @dismissals = current_user.place_duplicate_dismissals.pluck(:group_key, :id).to_h
      @hidden_clusters, @clusters = groups.partition { |group| @dismissals.key?(group.key) }
    else
      @places = Places::ListQuery.new(user: current_user, params:).call
                                 .includes(:tags).page(params[:page]).per(20).load
    end
  end

  def bulk_update
    perform_place_bulk_action(params[:operation].presence_in(%w[add_tag remove_tag archive unarchive]))
  end

  def bulk_destroy
    perform_place_bulk_action('delete')
  end

  def bulk_merge
    perform_place_bulk_action('merge')
  end

  def new
    name = if params[:home].present? then I18n.t('trip_detection.home_place_name')
           elsif params[:work].present? then I18n.t('places.shortcuts.work_place_name')
           end
    @place = current_user.places.new(name:)
  end

  def edit; end

  def show
    @place = current_user.places.includes(:tags).find(params[:id])
    prepare_drawer
  end

  def create
    @place = current_user.places.build(place_params.except(:tag_ids))
    @place.user_named = true
    @place.reattribute_suggested_visits_on_create = true
    visit = visit_for_attachment

    if save_place_and_attach_visit(visit)
      @place = current_user.places.includes(:tags, :active_visits).find(@place.id)

      respond_to do |format|
        format.html do
          redirect_to place_path(@place, place_list_params), notice: I18n.t('controllers.places.created'),
                                                            status: :see_other
        end
        format.turbo_stream do
          render turbo_stream: [
            turbo_stream.replace('place-creation-data', html: place_data_element(visit_id: visit&.id)),
            stream_flash(:success, I18n.t('controllers.places.created'))
          ]
        end
      end
    else
      respond_to do |format|
        format.html { render :new, status: :unprocessable_content }
        format.turbo_stream do
          render turbo_stream: stream_flash(:error, @place.errors.full_messages.join(', '))
        end
      end
    end
  end

  def update
    # A Home keeps its period in its Home periods; date fields left on an open edit form are ignored.
    ignored = @place.homes.exists? ? %i[tag_ids started_on ended_on] : %i[tag_ids]
    if @place.update(place_params.except(*ignored))
      @place.adopt!
      set_tags if params[:place]&.key?(:tag_ids)
      @place = current_user.places.includes(:tags, :active_visits).find(@place.id)

      respond_to do |format|
        format.html do
          redirect_to place_path(@place, place_list_params), notice: I18n.t('controllers.places.updated'),
                                                            status: :see_other
        end
        format.turbo_stream do
          streams = [turbo_stream.replace('place-creation-data', html: place_data_element(updated: true))]
          streams.unshift(drawer_stream) if drawer_request?
          streams << stream_flash(:success, I18n.t('controllers.places.updated'))
          render turbo_stream: streams
        end
      end
    else
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: [drawer_stream, stream_flash(:error, @place.errors.full_messages.join(', '))],
                 status: :unprocessable_content
        end
        format.html { render :edit, status: :unprocessable_content }
      end
    end
  end

  def nearby
    return head :bad_request unless params[:latitude].present? && params[:longitude].present?

    radius = params[:radius]&.to_f || 0.5

    results = Places::NearbySearch.new(
      user: current_user,
      latitude: params[:latitude].to_f,
      longitude: params[:longitude].to_f,
      radius: radius,
      limit: params[:limit]&.to_i || 5
    ).call

    render partial: 'places/nearby_places', locals: {
      places: results, radius: radius, max_radius: 1.5
    }
  end

  def destroy
    Places::Destroy.new(user: current_user, place: @place).call

    message = I18n.t('controllers.places.place_was_successfully_destroyed')
    if params[:map_panel] == '1' && request.format.turbo_stream?
      render turbo_stream: [
        turbo_stream.replace('place-creation-data', html: helpers.tag.div(
          id: 'place-creation-data', data: { deleted_id: @place.id }, class: 'hidden'
        )),
        stream_flash(:success, message)
      ]
    else
      redirect_to places_url(place_list_params), notice: message, status: :see_other
    end
  end

  def confirm
    @place.update!(source: :manual, name_locked_at: (Time.current unless @place.name == Place::DEFAULT_NAME))
    @place.adopt!

    redirect_to places_url(place_list_params),
                notice: I18n.t('controllers.places.updated'), status: :see_other
  end

  def merge
    duplicate = current_user.places.where.not(id: @place.id).find(params[:duplicate_place_id])
    duplicate_name = duplicate.name
    Places::Merge.new(user: current_user, survivor: @place, duplicate: duplicate).call

    @place = current_user.places.includes(:tags).find(@place.id)
    @recent_visits = @place.visits.active.order(started_at: :desc).limit(5)
    @merge_candidates = merge_candidates_for(@place)

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.update(
            'place-drawer',
            partial: 'places/drawer',
            locals: { place: @place, recent_visits: @recent_visits, merge_candidates: @merge_candidates }
          ),
          turbo_stream.replace('place-creation-data',
                               html: place_data_element(updated: true, removed_id: duplicate.id)),
          stream_flash(
            :success,
            I18n.t('controllers.places.merged', duplicate: duplicate_name, survivor: @place.name)
          )
        ]
      end
      format.html do
        redirect_to places_url,
                    notice: I18n.t('controllers.places.merged', duplicate: duplicate_name, survivor: @place.name)
      end
    end
  rescue Places::Merge::VisitConflict => e
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: stream_flash(:error, e.flash_message), status: :unprocessable_content
      end
      format.html { redirect_to places_url, alert: e.flash_message, status: :see_other }
    end
  end

  private

  def set_place
    @place = current_user.places.find(params[:id])
  end

  def prepare_drawer
    @recent_visits = @place.visits.active.order(started_at: :desc).limit(5)
    @merge_candidates = merge_candidates_for(@place)
  end

  def drawer_stream
    prepare_drawer
    turbo_stream.update('place-drawer', partial: 'places/drawer', locals: {
                          place: @place, recent_visits: @recent_visits, merge_candidates: @merge_candidates
                        })
  end

  def drawer_request?
    request.headers['Turbo-Frame'] == 'place-drawer'
  end

  def place_params
    params.require(:place).permit(:name, :latitude, :longitude, :source, :note, :visit_radius, :geofence, :archived,
                                  :started_on, :ended_on, tag_ids: [])
  end

  def tag_ids
    ids = params.dig(:place, :tag_ids)
    Array(ids).compact_blank
  end

  def merge_candidates_for(place)
    query = params[:merge_query].to_s.strip
    scope = current_user.places.where.not(id: place.id).where.not(lonlat: nil)
    scope = if query.length >= 2
              scope.where('name ILIKE ?', "%#{Place.sanitize_sql_like(query)}%")
            else
              scope.near([place.lat, place.lon], MERGE_NEARBY_RADIUS_KM, :km)
            end

    scope.with_distance([place.lat, place.lon], :km)
         .order(Arel.sql('distance_in_km ASC'), :name)
         .limit(MERGE_CANDIDATE_LIMIT)
  end

  def add_tags
    tags = current_user.tags.where(id: tag_ids)
    @place.tags << tags
  end

  def set_tags
    tags = current_user.tags.where(id: tag_ids)
    @place.tags = tags
  end

  def place_data_element(updated: false, visit_id: nil, removed_id: nil)
    data = { created: !updated, updated: updated, visit_id: visit_id, removed_id: removed_id }
    # A fresh masker, not the memoized one: this request may have just changed the zones.
    if Maps::PrivacyZoneMasker.new(current_user).mask_places(current_user.places.where(id: @place.id)).exists?
      data[:place] = serialize_place(@place).to_json
    else
      data[:duplicate_id] = removed_id
      data[:removed_id] = @place.id
    end

    helpers.tag.div(id: 'place-creation-data', data: data, class: 'hidden')
  end

  def visit_for_attachment
    return if params[:visit_id].blank?

    current_user.scoped_visits.find(params[:visit_id])
  end

  def save_place_and_attach_visit(visit)
    Place.transaction do
      return false unless @place.save

      add_tags if tag_ids.present?
      @place.tags |= [Tag.work_tag!(current_user)] if params.dig(:place, :work) == '1'
      # A new Home takes the dates of the form as its period.
      if params.dig(:place, :home) == '1'
        current_user.homes.create!(place: @place, started_on: @place.started_on, ended_on: @place.ended_on)
      end
      visit&.clear_echoed_name
      visit&.update!(place: @place, area: nil, location_label: @place.name, status: :confirmed)
    end

    true
  end

  def serialize_place(place)
    {
      id: place.id, name: place.name, name_locked: place.name_locked?, latitude: place.lat, longitude: place.lon,
      source: place.source, note: place.note, visit_radius: place.visit_radius, geofence: place.geofence,
      archived: place.archived?, icon: place.tags.first&.icon,
      color: place.tags.first&.color, visits_count: place.active_visits.size,
      tags: place.tags.map { |t| { id: t.id, name: t.name, icon: t.icon, color: t.color } }
    }
  end
end
