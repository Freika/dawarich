# frozen_string_literal: true

module Users
  module WrappedHelper
    SELF_HOSTED_STICKER_URL =
      'https://dawarich.app/wrapped?utm_source=wrapped&utm_medium=self_hosted&utm_campaign=wrapped_2026'

    def wrapped_sticker_url(digest)
      return SELF_HOSTED_STICKER_URL if DawarichSettings.self_hosted?

      shared_users_digest_url(digest.sharing_uuid) if digest.public_accessible?
    end

    def wrapped_shareable_scene_keys(digest, distance_unit)
      Users::Digests::Wrapped::Scenes.new(digest, distance_unit:)
                                     .public(digest.wrapped_visibility)
                                     .map { |scene| scene[:key] }
    end

    def wrapped_refreshable?(digest)
      return false unless current_user.active?

      current_year = Time.current.in_time_zone(current_user.timezone_iana).year
      digest.year == current_year && Users::Digests::YearPolicy.generatable?(digest.year, user: current_user)
    end
  end
end
