# frozen_string_literal: true

class Users::WrappedController < ApplicationController
  before_action :authenticate_user!
  before_action :set_digest

  def show
    @distance_unit = distance_unit
    @scenes = Users::Digests::Wrapped::Scenes.new(@digest, distance_unit: @distance_unit)
  end

  def image
    response.headers['Cache-Control'] = 'private, no-store'
    return head :not_found unless Users::Digests::Wrapped::Scenes.new(@digest, distance_unit:).eligible?

    send_data card_png, type: 'image/png', disposition: 'inline'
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

  def card_png
    scene = params[:scene].to_sym
    visibility = @digest.wrapped_visibility
    cache_key = "wrapped/story/v1/#{@digest.cache_key_with_version}/#{I18n.locale}/#{distance_unit}/#{scene}/" \
                "#{::Digest::SHA256.hexdigest(visibility.to_json)}"

    Rails.cache.fetch(cache_key, expires_in: 1.hour) do
      Users::Digests::Wrapped::Card.new(@digest, format: :story, scene:, distance_unit:, visibility:).call
    end
  end
end
