# frozen_string_literal: true

module UserFamily
  extend ActiveSupport::Concern

  # Family ownership check for deletion is handled by:
  # - Controller: checks can_delete_account? before soft-deleting
  # - Users::Destroy service: validates before hard-deleting

  included do
    has_one :family_membership, dependent: :destroy, class_name: 'Family::Membership'
    has_one :family, through: :family_membership
    has_one :created_family, class_name: 'Family', foreign_key: 'creator_id', inverse_of: :creator, dependent: :destroy
    has_many :sent_family_invitations, class_name: 'Family::Invitation', foreign_key: 'invited_by_id',
             inverse_of: :invited_by, dependent: :destroy
    has_many :sent_location_requests, class_name: 'Family::LocationRequest', foreign_key: 'requester_id',
             inverse_of: :requester, dependent: :destroy
    has_many :received_location_requests, class_name: 'Family::LocationRequest', foreign_key: 'target_user_id',
             inverse_of: :target_user, dependent: :destroy
  end

  DEFAULT_HISTORY_WINDOW = '7d'

  def in_family?
    family_membership.present?
  end

  def family_map_sharing_active?
    return false unless feature_enabled?(:family) && in_family?

    family.members.any?(&:family_sharing_enabled?)
  end

  def family_owner?
    family_membership&.owner? == true
  end

  def can_delete_account?
    return true unless family_owner?
    return true unless family

    family.members.count <= 1
  end

  def family_sharing_enabled?
    feature_enabled?(:family) && family_sharing_stored?
  end

  # The stored choice, regardless of the family feature toggle: departure
  # cleanup must clear it even while the user has family switched off.
  def family_sharing_stored?
    return false unless in_family?

    sharing_settings = settings_hash.dig('family', 'location_sharing')
    return false unless sharing_settings.is_a?(Hash)
    return false unless sharing_settings['enabled'] == true

    expires_at = sharing_settings['expires_at']
    expires_at.blank? || Time.zone.parse(expires_at).future?
  end

  def update_family_location_sharing!(enabled, duration: nil, share_history: nil, history_window: nil,
                                      history_before_sharing: nil)
    return false unless in_family?

    unless settings.is_a?(Hash)
      errors.add(:settings, :invalid)
      raise ActiveRecord::RecordInvalid, self
    end

    current_settings = settings
    current_settings['family'] ||= {}

    if enabled
      existing_started_at = current_settings.dig('family', 'location_sharing', 'started_at')
      existing_share_history = current_settings.dig('family', 'location_sharing', 'share_history')
      existing_history_window = current_settings.dig('family', 'location_sharing', 'history_window')
      existing_duration = current_settings.dig('family', 'location_sharing', 'duration')
      existing_expires_at = current_settings.dig('family', 'location_sharing', 'expires_at')

      sharing_config = { 'enabled' => true }
      sharing_config['started_at'] = existing_started_at || Time.current.iso8601
      sharing_config['share_history'] = share_history.nil? ? (existing_share_history || false) : share_history
      validated_window = validate_history_window(history_window || existing_history_window)
      sharing_config['history_window'] = validated_window
      # Old clients and existing shares retain their original privacy boundary.
      # Only an explicit confirmation may grant access to earlier points.
      previous_consent = current_settings.dig('family', 'location_sharing', 'history_before_sharing') == true
      consent = history_before_sharing.nil? ? previous_consent : history_before_sharing == true
      sharing_config['history_before_sharing'] = sharing_config['share_history'] && consent

      if duration.present?
        expiration_time = sharing_expiration_time(duration)

        sharing_config['expires_at'] = expiration_time.iso8601 if expiration_time
        sharing_config['duration'] = duration
      elsif existing_duration.present?
        sharing_config['duration'] = existing_duration
        carried_expiry = carried_sharing_expiry(existing_duration, existing_expires_at)
        sharing_config['expires_at'] = carried_expiry.iso8601 if carried_expiry
      end

      current_settings['family']['location_sharing'] = sharing_config
    else
      current_settings['family']['location_sharing'] = { 'enabled' => false }
    end

    update!(settings: current_settings)
  end

  def family_sharing_expires_at
    sharing_settings = settings_hash.dig('family', 'location_sharing')
    return nil unless sharing_settings.is_a?(Hash)

    expires_at = sharing_settings['expires_at']
    Time.zone.parse(expires_at) if expires_at.present?
  rescue ArgumentError
    nil
  end

  def family_sharing_duration
    settings_hash.dig('family', 'location_sharing', 'duration') || 'permanent'
  end

  def family_sharing_started_at
    started_at = settings_hash.dig('family', 'location_sharing', 'started_at')
    return nil if started_at.blank?

    Time.zone.parse(started_at)
  rescue ArgumentError
    nil
  end

  def family_share_history?
    settings_hash.dig('family', 'location_sharing', 'share_history') == true
  end

  def family_history_window
    settings_hash.dig('family', 'location_sharing', 'history_window') || DEFAULT_HISTORY_WINDOW
  end

  def family_history_before_sharing?
    settings_hash.dig('family', 'location_sharing', 'history_before_sharing') == true
  end

  # Returns points within the given date range, scoped by sharing start time,
  # history window preference, and capped at 1 year maximum.
  # Points are ordered by timestamp ascending.
  def family_history_points(start_at:, end_at:)
    return Point.none unless family_sharing_enabled?
    return Point.none unless family_share_history?

    started_at = family_sharing_started_at
    return Point.none unless started_at || family_history_before_sharing?

    # Apply history window preference
    window_start = case family_history_window
                   when '24h' then 24.hours.ago
                   when '7d' then 7.days.ago
                   when '30d' then 30.days.ago
                   when 'all' then 1.year.ago
                   else 7.days.ago
                   end

    effective_start = [start_at, window_start]
    effective_start << started_at unless family_history_before_sharing?
    effective_start = effective_start.max

    return Point.none if effective_start >= end_at

    scoped_points
      .complete
      .not_anomaly
      .where('timestamp >= ? AND timestamp <= ?', effective_start.to_i, end_at.to_i)
      .order(timestamp: :asc)
  end

  VALID_HISTORY_WINDOWS = %w[24h 7d 30d all].freeze

  def latest_location_for_family
    return nil unless family_sharing_enabled?

    visible_points = Maps::PrivacyZoneMasker.new(self).mask_points(points.complete.not_anomaly)
    latest_point = visible_points.select(:lonlat, :timestamp).order(timestamp: :desc).first

    return nil unless latest_point

    {
      user_id: id,
      email: email,
      name: display_name,
      latitude: latest_point.lat,
      longitude: latest_point.lon,
      timestamp: latest_point.timestamp,
      updated_at: Time.zone.at(latest_point.timestamp)
    }
  end

  private

  def sharing_expiration_time(duration)
    case duration
    when '1h' then 1.hour.from_now
    when '6h' then 6.hours.from_now
    when '12h' then 12.hours.from_now
    when '24h' then 24.hours.from_now
    when 'permanent' then nil
    else duration.to_i.hours.from_now if duration.to_i.positive?
    end
  end

  # Re-enabling without an explicit duration keeps a still-active expiry,
  # but an already-lapsed one is re-armed from the preserved duration so the
  # share stays time-boxed instead of silently staying off (or going permanent).
  def carried_sharing_expiry(existing_duration, existing_expires_at)
    return nil if existing_expires_at.blank?

    existing_expiry = begin
      Time.zone.parse(existing_expires_at)
    rescue ArgumentError
      nil
    end
    return existing_expiry if existing_expiry&.future?

    sharing_expiration_time(existing_duration)
  end

  def validate_history_window(window)
    VALID_HISTORY_WINDOWS.include?(window) ? window : DEFAULT_HISTORY_WINDOW
  end
end
