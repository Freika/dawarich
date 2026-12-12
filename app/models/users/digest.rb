# frozen_string_literal: true

class Users::Digest < ApplicationRecord
  self.table_name = 'digests'

  include DistanceConvertible
  include PubliclyShareable

  DEFAULT_SHARING_EXPIRATION = '24h'

  EARTH_CIRCUMFERENCE_KM = 40_075
  MOON_DISTANCE_KM = 384_400
  WRAPPED_VISIBILITY_DEFAULTS = {
    'map' => true,
    'distance' => true,
    'counts' => true,
    'transport' => true,
    'year_over_year' => true,
    'city_names' => false,
    'time_by_country' => false,
    'monthly' => false
  }.freeze

  belongs_to :user

  validates :year, :period_type, presence: true
  validates :year, uniqueness: { scope: %i[user_id month period_type] }
  validates :month, presence: true, if: :monthly?
  validates :month, inclusion: { in: 1..12 }, allow_nil: true

  before_create :generate_sharing_uuid

  enum :generation_status, { ready: 0, queued: 1, calculating: 2, failed: 3 }, prefix: :generation

  def self.for_year_generation(user, year)
    user.with_lock do
      digest = user.digests.yearly.find_or_initialize_by(year: year)
      digest.update!(generation_status: :calculating)
      digest
    end
  end

  # Sidekiq loses in-flight jobs on SIGKILL, so a generation that never
  # reported back stops blocking a new request after this window.
  GENERATION_STALE_AFTER = 6.hours

  def generation_pending?
    (generation_queued? || generation_calculating?) && updated_at > GENERATION_STALE_AFTER.ago
  end

  enum :period_type, { monthly: 0, yearly: 1 }

  # Versioned by updated_at, so a recalculated digest never reads a stale entry.
  def insights_cache_key
    "insights/yearly_digest/#{user_id}/#{year}/#{updated_at.to_i}"
  end

  # A digest stored before the names were unified can hold one country twice.
  def toponyms
    Countries::NameAliases.merge_toponyms(super)
  end

  def first_time_visits
    merge_stored_countries(super) { |names| names.map { |name| Countries::NameAliases.canonical(name) }.uniq }
  end

  def time_spent_by_location
    merge_stored_countries(super) { |rows| Countries::NameAliases.merge_minutes(rows) }
  end

  # Wrapped links may never expire; PubliclyShareable only knows timed links.
  def sharing_expired?
    return false if sharing_settings.try(:[], 'expiration') == 'never'

    super
  end

  def generate_new_sharing_uuid!
    update!(sharing_uuid: SecureRandom.uuid)
  end

  def enable_sharing!(expiration: DEFAULT_SHARING_EXPIRATION)
    expiration = DEFAULT_SHARING_EXPIRATION unless expiration == 'never' || SHARING_DURATIONS.key?(expiration)

    merge_sharing_settings!(
      { 'enabled' => true, 'expiration' => expiration,
        'expires_at' => SHARING_DURATIONS[expiration]&.from_now&.iso8601 },
      sharing_uuid: sharing_uuid || SecureRandom.uuid
    )
  end

  def disable_sharing!
    merge_sharing_settings!({ 'enabled' => false, 'expiration' => nil, 'expires_at' => nil })
  end

  def wrapped_visibility
    stored = stored_wrapped_visibility.slice(*WRAPPED_VISIBILITY_DEFAULTS.keys)
    WRAPPED_VISIBILITY_DEFAULTS.merge(stored.transform_values { |value| ActiveModel::Type::Boolean.new.cast(value) })
  end

  def wrapped_visible?(key)
    wrapped_visibility.fetch(key.to_s, false)
  end

  def update_wrapped_visibility!(params)
    coerced = params.to_h.stringify_keys.slice(*WRAPPED_VISIBILITY_DEFAULTS.keys)
                    .transform_values { |value| ActiveModel::Type::Boolean.new.cast(value) }

    merge_sharing_settings!({ 'wrapped' => stored_wrapped_visibility.merge(coerced) })
  end

  def wrapped_nudged?
    sharing_settings.try(:[], 'wrapped_nudge_sent_at').present?
  end

  def mark_wrapped_nudged!
    merge_sharing_settings!({ 'wrapped_nudge_sent_at' => Time.current.iso8601 })
  end

  def countries_count
    return 0 unless toponyms.is_a?(Array)

    toponyms.count { |t| t['country'].present? }
  end

  def cities_count
    return 0 unless toponyms.is_a?(Array)

    toponyms.sum { |t| t['cities']&.count || 0 }
  end

  def first_time_countries
    first_time_visits['countries'] || []
  end

  def first_time_cities
    first_time_visits['cities'] || []
  end

  def top_countries_by_time
    time_spent_by_location['countries'] || []
  end

  def top_cities_by_time
    time_spent_by_location['cities'] || []
  end

  def yoy_distance_change
    year_over_year['distance_change_percent']
  end

  def yoy_countries_change
    year_over_year['countries_change']
  end

  def yoy_cities_change
    year_over_year['cities_change']
  end

  def previous_year
    year_over_year['previous_year']
  end

  def total_countries_all_time
    all_time_stats['total_countries'] || 0
  end

  def total_cities_all_time
    all_time_stats['total_cities'] || 0
  end

  def total_distance_all_time
    (all_time_stats['total_distance'] || 0).to_i
  end

  # Monthly digest specific methods
  # Returns daily distances as array of [day, distance] pairs sorted by day.
  # Storage format is a string-keyed hash (normalized by CalculateMonth);
  # legacy/yearly digests may still be in array form.
  def daily_distances
    case monthly_distances
    when Array then monthly_distances
    when Hash  then monthly_distances.map { |day, distance| [day.to_i, distance] }.sort_by(&:first)
    else []
    end
  end

  def active_days_count
    daily_distances.count { |pair| pair[1].to_i.positive? }
  end

  def days_in_month
    return nil unless month

    Date.new(year, month, -1).day
  end

  def weekly_pattern
    return [] unless month.present? && daily_distances.any?

    pattern = Array.new(7, 0)
    daily_distances.each do |day, distance|
      date = Date.new(year, month, day.to_i)
      dow = (date.wday + 6) % 7 # Monday = 0
      pattern[dow] += distance.to_i
    end
    pattern
  end

  def mom_distance_change
    year_over_year['distance_change_percent'] if monthly?
  end

  def mom_countries_change
    year_over_year['countries_change'] if monthly?
  end

  # Travel patterns accessors
  def time_of_day_distribution
    travel_patterns['time_of_day'] || {}
  end

  def seasonality
    travel_patterns['seasonality'] || {}
  end

  def activity_breakdown
    travel_patterns['activity_breakdown'] || {}
  end

  def transport_shares(limit: nil)
    ranked = activity_breakdown.except('stationary', 'unknown')
                               .filter_map { |mode, stats| [mode, stats['percentage'].to_i] if stats.is_a?(Hash) }
                               .select { |_mode, percentage| percentage.positive? }
                               .sort_by { |mode, percentage| [-percentage, mode] }
    limit ? ranked.first(limit) : ranked
  end

  def self.transport_mode_name(mode)
    I18n.t("transportation_modes.#{mode}", default: mode.humanize)
  end

  # Digests built before Wrapped have no stored codes; their canonical country names match the countries table.
  def visited_country_codes
    travel_patterns.to_h['visited_country_codes'] || legacy_country_codes
  end

  def month_name
    return nil unless month

    I18n.l(Date.new(year, month), format: :month_name)
  end

  def untracked_days
    days_in_year = Date.leap?(year) ? 366 : 365
    [days_in_year - total_tracked_days, 0].max.round(1)
  end

  def distance_km
    distance.to_f / 1000
  end

  def distance_comparison_text
    if distance_km >= MOON_DISTANCE_KM
      percentage = ((distance_km / MOON_DISTANCE_KM) * 100).round(1)
      I18n.t('helpers.users.digests.moon_distance', percentage:)
    else
      percentage = ((distance_km / EARTH_CIRCUMFERENCE_KM) * 100).round(1)
      I18n.t('helpers.users.digests.earth_circumference', percentage:)
    end
  end

  private

  def merge_stored_countries(summary)
    return summary unless summary.is_a?(Hash) && summary['countries'].is_a?(Array)

    summary.merge('countries' => yield(summary['countries']))
  end

  def stored_wrapped_visibility
    wrapped = sharing_settings.try(:[], 'wrapped')
    wrapped.is_a?(Hash) ? wrapped : {}
  end

  def legacy_country_codes
    return [] unless toponyms.is_a?(Array)

    @legacy_country_codes ||= Country.where(name: toponyms.grep(Hash).filter_map { |entry| entry['country'].presence })
                                     .where.not(iso_a2: Users::Digests::Wrapped::WorldMap::UNKNOWN_ISO_A2)
                                     .distinct.pluck(:iso_a2)
  end

  def merge_sharing_settings!(attributes, **extra)
    update!(sharing_settings: (sharing_settings || {}).merge(attributes), **extra)
  end

  def generate_sharing_uuid
    self.sharing_uuid ||= SecureRandom.uuid
  end

  def total_tracked_days
    (total_tracked_minutes / 1440.0).round(1)
  end

  def total_tracked_minutes
    # Use total_country_minutes if available (new digests),
    # fall back to summing top_countries_by_time (existing digests)
    time_spent_by_location['total_country_minutes'] ||
      top_countries_by_time.sum { |country| country['minutes'].to_i }
  end
end
