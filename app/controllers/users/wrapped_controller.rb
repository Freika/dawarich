# frozen_string_literal: true

class Users::WrappedController < ApplicationController
  include WrappedCardCache

  before_action :authenticate_user!
  before_action :set_digest

  def show
    @distance_unit = distance_unit
    @scenes = Users::Digests::Wrapped::Scenes.new(@digest, distance_unit: @distance_unit)
    return if @digest.travel_patterns.to_h.key?('first_entry_dates') || !@scenes.eligible?

    Users::Digests::Yearly::EntryDatesJob.perform_later(current_user.id, @digest.id)
  end

  def dismiss
    return head :not_found unless @digest.generation_ready?

    @digest.dismiss_wrapped_banner!
    respond_to do |format|
      format.turbo_stream { render turbo_stream: turbo_stream.remove("wrapped-invitation-#{@digest.year}") }
      format.html { redirect_back fallback_location: users_digests_path, allow_other_host: false, status: :see_other }
    end
  end

  def image
    response.headers['Cache-Control'] = 'private, no-store'
    return head :not_found if params.key?(:v) && params[:v] != @digest.wrapped_card_version
    return head :not_found unless Users::Digests::Wrapped::Scenes.new(@digest, distance_unit:).eligible?

    png = wrapped_card_png(@digest, format: :story, scene: params[:scene].to_sym, distance_unit:)
    send_data png, type: 'image/png', disposition: 'inline'
  rescue Users::Digests::Wrapped::Card::SceneUnavailable
    head :not_found
  end

  private

  def set_digest
    @digest = current_user.digests.yearly.find_by!(year: params[:year])
  rescue ActiveRecord::RecordNotFound
    return head :not_found unless action_name == 'show'

    redirect_to users_digests_path, alert: I18n.t('controllers.users.digests.digest_not_found')
  end

  def distance_unit
    current_user.safe_settings.distance_unit || 'km'
  end
end
