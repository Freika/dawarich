# frozen_string_literal: true

class Users::WrappedController < ApplicationController
  include WrappedCardCache

  before_action :authenticate_user!
  before_action :set_digest

  def show
    @distance_unit = distance_unit
    @scenes = Users::Digests::Wrapped::Scenes.new(@digest, distance_unit: @distance_unit)
  end

  def image
    response.headers['Cache-Control'] = 'private, no-store'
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
    return head :not_found if action_name == 'image'

    redirect_to users_digests_path, alert: I18n.t('controllers.users.digests.digest_not_found')
  end

  def distance_unit
    current_user.safe_settings.distance_unit || 'km'
  end
end
