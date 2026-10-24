# frozen_string_literal: true

module WrappedCardCache
  extend ActiveSupport::Concern

  private

  def wrapped_card_png(digest, format:, scene:, distance_unit:)
    visibility = digest.wrapped_visibility
    cache_key = "wrapped/#{format}/v1/#{digest.cache_key_with_version}/#{I18n.locale}/#{distance_unit}/#{scene}/" \
                "#{::Digest::SHA256.hexdigest(visibility.to_json)}"

    Rails.cache.fetch(cache_key, expires_in: 1.hour) do
      Users::Digests::Wrapped::Card.new(digest, format:, scene:, distance_unit:, visibility:).call
    end
  end
end
