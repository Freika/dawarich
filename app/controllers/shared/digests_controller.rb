# frozen_string_literal: true

class Shared::DigestsController < ApplicationController
  include DefaultDateTimePreferences
  include FlashStreamable
  include SharingToggleable
  include WrappedCardCache

  helper Users::DigestsHelper
  helper CountryFlagHelper

  before_action :authenticate_user!, except: %i[show image]
  before_action :authenticate_active_user!, only: :update, unless: :revoking_access?

  def show
    response.headers['Cache-Control'] = 'private, no-store'
    @digest = Users::Digest.find_by(sharing_uuid: params[:uuid])

    unless @digest&.public_accessible? && @digest.user
      return redirect_to root_path,
                         alert: I18n.t('controllers.shared.digests.shared_digest_not_found_or_no_longer_available')
    end

    @user = @digest.user
    @distance_unit = public_distance_unit

    I18n.with_locale(@user.locale) do
      @scenes = Users::Digests::Wrapped::Scenes.new(@digest, distance_unit: @distance_unit)
      render 'users/digests/public_year'
    end
  end

  def image
    response.headers['Cache-Control'] = 'private, no-store'
    digest = Users::Digest.yearly.find_by(sharing_uuid: params[:uuid])
    return head :not_found unless digest&.public_accessible? && digest.user

    @user = digest.user
    I18n.with_locale(@user.locale) do
      distance_unit = public_distance_unit
      return head :not_found unless Users::Digests::Wrapped::Scenes.new(digest, distance_unit:).eligible?

      png = wrapped_card_png(digest, format: params[:card].to_sym, scene: :summary, distance_unit:)
      send_data png, type: 'image/png', disposition: 'inline'
    end
  end

  def update
    @year = params[:year].to_i
    @digest = current_user.digests.yearly.find_by(year: @year)

    return head :not_found unless @digest

    # Visibility, link state and the nudge marker share a single JSON column.
    @digest.with_lock do
      if params.key?(:sharing_version) && params[:sharing_version] != @digest.sharing_version
        flash[:alert] = I18n.t('controllers.shared.digests.failed_to_update_sharing_settings')
        return head :conflict
      end

      @digest.update_wrapped_visibility!(visibility_params) if params.key?(:visibility)
      # An unchecked modal switch sends no field. Wrapped sends only changed switches.
      toggle_sharing if params.key?(:enabled) || !wrapped_source?
      response.set_header('X-Digest-Sharing-Version', @digest.sharing_version)
    end

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          *(wrapped_source? ? wrapped_streams : [sharing_link_stream]),
          stream_flash(:success, I18n.t('controllers.shared.digests.auto_saved'))
        ]
      end
      format.json do
        render json: { success: true, sharing_url: @sharing_url, message: @message }
      end
    end
  rescue StandardError => e
    ExceptionReporter.call(e, 'Failed to update digest sharing settings')
    status = wrapped_source? || params.key?(:sharing_version) ? :unprocessable_content : :ok
    render_sharing_failure(I18n.t('controllers.shared.digests.failed_to_update_sharing_settings'), status:)
  end

  private

  # Owners must be able to take a permanent link down after their subscription lapses.
  def revoking_access?
    return false if params.key?(:visibility) || params.key?(:regenerate)

    params[:enabled] == '0' || (!wrapped_source? && !params.key?(:enabled))
  end

  def public_distance_unit
    @user.safe_settings.distance_unit || 'km'
  end

  def toggle_sharing
    if params[:enabled] == '1'
      if wrapped_source? && params[:regenerate] == '1'
        return unless @digest.public_accessible?

        @digest.generate_new_sharing_uuid!
      else
        @digest.enable_sharing!(expiration: requested_expiration)
      end
      @sharing_url = shared_users_digest_url(@digest.sharing_uuid)
      @message = I18n.t('controllers.shared.digests.sharing_enabled')
    else
      @digest.disable_sharing!
      @sharing_url = ''
      @message = I18n.t('controllers.shared.digests.sharing_disabled')
    end
  end

  def wrapped_source?
    params[:source] == 'wrapped'
  end

  def requested_expiration
    wrapped_source? ? 'never' : params[:expiration] || '24h'
  end

  def visibility_params
    params.require(:visibility).permit(*Users::Digest::WRAPPED_VISIBILITY_DEFAULTS.keys).to_h
  end

  def sharing_link_stream
    turbo_stream.replace('sharing-link-display', partial: 'shared/sharing_link', locals: { sharing_url: @sharing_url })
  end

  def wrapped_streams
    distance_unit = current_user.safe_settings.distance_unit || 'km'
    shareable = helpers.wrapped_shareable_scene_keys(@digest, distance_unit)
    streams = Users::Digests::Wrapped::Scenes.new(@digest, distance_unit:).all.map do |scene|
      turbo_stream.replace("wrapped-actions-#{scene[:key]}",
                           partial: 'users/wrapped/scene_actions',
                           locals: { digest: @digest, scene:, shareable: shareable.include?(scene[:key]) })
    end

    streams << turbo_stream.replace('wrapped-share-link', partial: 'users/wrapped/share_link',
                                                          locals: { digest: @digest })
    if DawarichSettings.self_hosted?
      streams << turbo_stream.update('wrapped-sharing-notice', partial: 'users/wrapped/sharing_notice',
                                                              locals: { digest: @digest })
    end
    streams
  end
end
