# frozen_string_literal: true

class Points::LiveBroadcaster
  attr_reader :user_id, :upserted_results, :payloads

  def initialize(user_id, upserted_results, payloads)
    @user_id = user_id
    @upserted_results = upserted_results
    @payloads = payloads
  end

  def call
    return if upserted_results.empty?

    user = User.find_by(id: user_id)
    return unless user

    live_map = user.safe_settings&.live_map_enabled
    family = family_sharing?(user)
    active_live = SharedLink.active.where(user_id: user_id, resource_type: :live).to_a
    return if !live_map && !family && active_live.empty?

    broadcast_live_points(user, live_map, family) if live_map || family

    broadcast_live_shares(user, active_live) if active_live.any?
  end

  private

  # A point inside a Privacy Zone goes to neither the owner's live map nor
  # the family channel.
  def broadcast_live_points(user, live_map, family)
    payloads_by_timestamp = payloads.index_by { |p| p[:timestamp].to_i }
    masker = Maps::PrivacyZoneMasker.new(user)

    upserted_results.each do |result|
      next if in_privacy_zone?(masker, result)

      payload = payloads_by_timestamp[result['timestamp'].to_i] || {}
      broadcast_points(user, result, payload) if live_map
      broadcast_family(user, result) if family
    end
  end

  def in_privacy_zone?(masker, result)
    masker.in_zone?(result['longitude'].to_f, result['latitude'].to_f)
  end

  def broadcast_live_shares(user, shares)
    latest = upserted_results.max_by { |r| r['timestamp'].to_i }
    return if latest.nil?

    point = SharedLinks::LivePoint.new(
      user,
      lat: latest['latitude'],
      lon: latest['longitude'],
      timestamp: latest['timestamp']
    ).call

    shares.each { |share| SharedLocationChannel.broadcast_to(share, point) }
  end

  # family_sharing_enabled? goes first: it answers from already-loaded data,
  # while the plan check loads the family and its owner on cloud.
  def family_sharing?(user)
    user.family_sharing_enabled? &&
      DawarichSettings.family_feature_available_for?(user)
  end

  def broadcast_points(user, result, payload)
    PointsChannel.broadcast_to(
      user,
      [
        result['latitude'].to_f,
        result['longitude'].to_f,
        payload[:battery].to_s,
        payload[:altitude].to_s,
        result['timestamp'].to_s,
        payload[:velocity].to_s,
        result['id'].to_s,
        ''
      ]
    )
  end

  def broadcast_family(user, result)
    timestamp = result['timestamp'].to_i

    FamilyLocationsChannel.broadcast_to(
      user.family,
      {
        user_id: user.id,
        email: user.email,
        name: user.display_name,
        email_initial: user.email.first.upcase,
        latitude: result['latitude'].to_f,
        longitude: result['longitude'].to_f,
        timestamp: timestamp,
        updated_at: Time.zone.at(timestamp).iso8601
      }
    )
  end
end
