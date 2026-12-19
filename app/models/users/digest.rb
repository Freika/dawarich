# frozen_string_literal: true

class Users::Digest < ApplicationRecord
  self.table_name = 'digests'

  include DistanceConvertible
  include PubliclyShareable

  DEFAULT_SHARING_EXPIRATION = '24h'

  EARTH_CIRCUMFERENCE_KM = 40_075
  MOON_DISTANCE_KM = 384_400
  PASSPORT_ONLY_DEFAULTS = { 'dates' => false, 'achievements' => false }.freeze
  WRAPPED_VISIBILITY_DEFAULTS = {
    'map' => true,
    'distance' => true,
    'counts' => true,
    'transport' => true,
    'year_over_year' => true,
    'city_names' => false,
    'time_by_country' => false,
    'monthly' => false
  }.merge(PASSPORT_ONLY_DEFAULTS).freeze

  # Pre-Wrapped links have no record of the plan at publication. Only distance
  # and counts were public on every plan.
  LIMITED_WRAPPED_VISIBILITY_DEFAULTS = WRAPPED_VISIBILITY_DEFAULTS.merge(
    'map' => false, 'transport' => false, 'year_over_year' => false
  ).freeze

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

  # Both sharing forms edit the same link. Ignore unrelated digest updates
  # (such as reminder delivery) when detecting a stale form.
  def sharing_version
    state = [id, sharing_uuid, public_accessible?, sharing_settings&.dig('expiration'),
             sharing_settings&.dig('expires_at'), wrapped_visibility]
    ::Digest::SHA256.hexdigest(state.to_json)
  end

  # A background download can start after the browser switched accounts or the owner hid a scene.
  def wrapped_card_version
    state = [id, wrapped_visibility, transport_shares, yoy_distance_change, yoy_countries_change]
    ::Digest::SHA256.hexdigest(state.to_json)
  end

  # The map uses points linked to countries. Monthly stats may still be missing
  # their names or may include countries without a code. Preserve their cities.
  def wrapped_stamp_entries
    entries = Array(toponyms).grep(Hash).select { |entry| entry['country'].present? }
    codes = travel_patterns.to_h['visited_country_codes']
    return entries if codes.blank?

    known = entries.pluck('country')
    extra = codes.uniq.filter_map { |code| missing_country_name(code, known) }
    entries + extra.uniq.sort.map { |name| { 'country' => name } }
  end

  def wrapped_eligible?
    return false unless distance&.positive?

    travel_patterns.to_h['visited_country_codes'].present? || wrapped_countries_count.positive?
  end

  def wrapped_countries_count
    [wrapped_stamp_entries.size, Array(travel_patterns.to_h['visited_country_codes']).uniq.size].max
  end

  # Historical totals may exclude countries known only from map codes.
  def wrapped_total_countries_all_time
    total = total_countries_all_time
    total >= wrapped_countries_count ? total : 0
  end

  def generate_new_sharing_uuid!
    update!(sharing_uuid: SecureRandom.uuid)
  end

  def enable_sharing!(expiration: DEFAULT_SHARING_EXPIRATION)
    expiration = DEFAULT_SHARING_EXPIRATION unless expiration == 'never' || SHARING_DURATIONS.key?(expiration)

    merge_sharing_settings!(
      { 'enabled' => true, 'expiration' => expiration, 'wrapped' => wrapped_visibility,
        'expires_at' => SHARING_DURATIONS[expiration]&.from_now&.iso8601 },
      sharing_uuid: public_accessible? && sharing_uuid.present? ? sharing_uuid : SecureRandom.uuid
    )
  end

  def disable_sharing!
    # Keep the switches the owner saw, including on links predating Wrapped.
    merge_sharing_settings!({ 'enabled' => false, 'expiration' => nil, 'expires_at' => nil,
                              'wrapped' => wrapped_visibility })
  end

  def wrapped_visibility
    stored = normalize_wrapped_visibility(stored_wrapped_visibility)
    # A plan change must never expand an already shared link.
    limited = sharing_enabled? || !user.full_access?
    defaults = limited ? LIMITED_WRAPPED_VISIBILITY_DEFAULTS : WRAPPED_VISIBILITY_DEFAULTS
    defaults.merge(stored)
  end

  def pre_wrapped_link?
    sharing_settings&.fetch('pre_wrapped', false) || (sharing_enabled? && stored_wrapped_visibility.empty?)
  end

  def wrapped_visible?(key)
    wrapped_visibility.fetch(key.to_s, false)
  end

  def update_wrapped_visibility!(params)
    coerced = normalize_wrapped_visibility(params.to_h.stringify_keys)

    merge_sharing_settings!({ 'wrapped' => wrapped_visibility.merge(coerced) })
  end

  def wrapped_banner_dismissed?
    sharing_settings&.dig('wrapped_banner_dismissed_at').present?
  end

  def dismiss_wrapped_banner!
    with_lock do
      next if wrapped_banner_dismissed?

      merge_sharing_settings!({ 'wrapped_banner_dismissed_at' => Time.current.iso8601 })
    end
  end

  def wrapped_nudged?
    sharing_settings.try(:[], 'wrapped_nudge_sent_at').present?
  end

  def mark_wrapped_nudged!
    merge_sharing_settings!({ 'wrapped_nudge_sent_at' => Time.current.iso8601 })
  end

  def countries_count
    return 0 unless toponyms.is_a?(Array)

    toponyms.grep(Hash).count { |t| t['country'].present? }
  end

  def cities_count
    return 0 unless toponyms.is_a?(Array)

    toponyms.grep(Hash).sum { |t| t['cities']&.count || 0 }
  end

  def first_time_countries
    names = first_time_visits['countries'] || []
    # Older Lite digests stored first visits from outside the annual data window.
    yearly? ? names & wrapped_stamp_entries.pluck('country') : names
  end

  def first_time_cities
    names = first_time_visits['cities'] || []
    return names unless yearly? && names.any?

    names & wrapped_stamp_entries.flat_map { |entry| Array(entry['cities']).pluck('city') }
  end

  def top_countries_by_time
    time_spent_by_location['countries'] || []
  end

  def top_cities_by_time
    time_spent_by_location['cities'] || []
  end

  def yoy_distance_change
    return if previous_year && unscoped_legacy_year?(previous_year)

    year_over_year['distance_change_percent']
  end

  def yoy_countries_change
    stored = year_over_year['countries_change']
    return stored unless yearly? && previous_year && !stored.nil?
    return if unscoped_legacy_year?(previous_year)

    # The stored delta only compares names in monthly stats. When possible,
    # use the same country counts the two annual passports actually display.
    previous = previous_year_digest
    return wrapped_countries_count - previous.wrapped_countries_count if previous

    stored if wrapped_countries_count == countries_count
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
    return [] if yearly? && unscoped_legacy_year?(year)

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

  def previous_year_digest
    return @previous_year_digest if defined?(@previous_year_digest)

    @previous_year_digest = user.digests.yearly.generation_ready.find_by(year: previous_year)
  end

  # Older reports contain whole-year aggregates which cannot be split back
  # into the part covered by a Lite subscription.
  def unscoped_legacy_year?(report_year)
    return false if travel_patterns.to_h.key?('activity_window_start')

    cutoff = user.data_window_start
    cutoff && cutoff > ActiveSupport::TimeZone[user.timezone_iana].local(report_year.to_i, 1, 1)
  end

  def merge_stored_countries(summary)
    return summary unless summary.is_a?(Hash) && summary['countries'].is_a?(Array)

    summary.merge('countries' => yield(summary['countries']))
  end

  def normalize_wrapped_visibility(values)
    values.slice(*WRAPPED_VISIBILITY_DEFAULTS.keys).to_h do |key, value|
      # Boolean.cast treats unfamiliar strings as true. Require an explicit opt-in for passport details.
      visible = if PASSPORT_ONLY_DEFAULTS.key?(key)
                  [true, 1, '1', 'true'].include?(value)
                else
                  ActiveModel::Type::Boolean.new.cast(value)
                end
      [key, visible]
    end
  end

  def stored_wrapped_visibility
    wrapped = sharing_settings.try(:[], 'wrapped')
    wrapped.is_a?(Hash) ? wrapped : {}
  end

  # Older country tables assign one ISO code to several territories. Keep
  # recorded names, and never infer visits to all territories from one code.
  def missing_country_name(code, known)
    @wrapped_names_by_code ||= begin
      mapping = Country.names_to_iso_a2
      mapping.keys.group_by { |name| mapping[name] }
    end
    names = @wrapped_names_by_code.fetch(code, [])
    return if names.intersect?(known)

    name = names.one? ? names.first : Countries::IsoCodeMapper.country_by_iso2(code)&.dig(:name)
    canonical = Countries::NameAliases.canonical(name)
    canonical unless known.include?(canonical)
  end

  def legacy_country_codes
    return [] unless toponyms.is_a?(Array)

    @legacy_country_codes ||= Country.where(name: toponyms.grep(Hash).filter_map { |entry| entry['country'].presence })
                                     .where.not(iso_a2: Users::Digests::Wrapped::WorldMap::UNKNOWN_ISO_A2)
                                     .distinct.pluck(:iso_a2)
  end

  def merge_sharing_settings!(attributes, **extra)
    # Remember the original audience when the first edit fills in the switches.
    settings = (sharing_settings || {}).merge(attributes)
    settings['pre_wrapped'] = true if pre_wrapped_link?
    update!(sharing_settings: settings, **extra)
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
