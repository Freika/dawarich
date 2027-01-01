# frozen_string_literal: true

class Immich::EnrichScan
  attr_reader :user, :start_date, :end_date, :tolerance

  DEFAULT_TOLERANCE = 1800 # 30 minutes in seconds

  MAX_PAGES = 10
  MAX_PAGE_BYTES = 4.megabytes
  FETCH_TIMEOUT = 30
  MAX_POINTS = 50_000
  DEFAULT_MAX_MATCHES = 1000

  def initialize(user, start_date: nil, end_date: nil, tolerance: DEFAULT_TOLERANCE)
    @user = user
    @start_date = start_date
    @end_date = end_date
    @tolerance = tolerance.to_i
  end

  def call
    return error_result(I18n.t('services.immich.configuration.url_missing')) if user.safe_settings.immich_url.blank?
    if user.safe_settings.immich_api_key.blank?
      return error_result(I18n.t('services.immich.configuration.api_key_missing'))
    end

    photos = Timeout.timeout(FETCH_TIMEOUT) { fetch_immich_photos }
    return error_result(I18n.t('services.immich.enrich_scan.failed_to_fetch_photos_from_immich')) unless photos

    matches = match_photos_to_points(photos)
    { matches:, total_without_geodata: photos.size, total_matched: matches.size }
  rescue Immich::RequestPhotos::LimitExceeded, Timeout::Error
    error_result(I18n.t('services.immich.enrich_scan.limit_reached')).merge(error_code: 'limit_reached')
  end

  private

  def fetch_immich_photos
    request = Immich::RequestPhotos.new(user, start_date: start_date || '1970-01-01', end_date:)
    photos = []
    success = request.each_page(max_pages: MAX_PAGES, max_response_bytes: MAX_PAGE_BYTES) do |page|
      page.each do |photo|
        next if geodata?(photo)

        photos << candidate(photo)
      end
    end
    photos if success
  end

  # Keep only the fields needed for matching, never whole pages of EXIF data.
  def candidate(photo)
    id = photo['id']
    name = photo['originalFileName']
    raise Immich::RequestPhotos::LimitExceeded unless id.is_a?(String) && id.bytesize <= 128
    raise Immich::RequestPhotos::LimitExceeded unless name.nil? || (name.is_a?(String) && name.bytesize <= 1024)

    { 'id' => id, 'originalFileName' => name, 'timestamp' => parse_photo_timestamp(photo) }
  end

  def geodata?(photo)
    lat = photo.dig('exifInfo', 'latitude')
    lon = photo.dig('exifInfo', 'longitude')

    lat.present? && lat != 0 && lon.present? && lon != 0
  end

  def match_photos_to_points(photos)
    return [] if photos.empty?

    # Load all relevant points in one query for batch optimization
    timestamps = photos.filter_map { |photo| photo['timestamp'] }
    return [] if timestamps.empty?

    min_ts = timestamps.min - tolerance
    max_ts = timestamps.max + tolerance

    points = user.points
                 .where(timestamp: min_ts..max_ts)
                 .where.not(lonlat: nil)
                 .select(:id, :timestamp, :lonlat)
                 .order(:timestamp, :id)
                 .limit(MAX_POINTS + 1)
                 .to_a
    raise Immich::RequestPhotos::LimitExceeded if points.size > MAX_POINTS

    return [] if points.empty?

    limit = max_matches
    matches = photos.lazy.filter_map { |photo| match_single_photo(photo, points) }
                    .take([limit + 1, photos.size].min).to_a
    raise Immich::RequestPhotos::LimitExceeded if matches.size > limit

    matches
  end

  def max_matches
    configured = Integer(ENV['IMMICH_ENRICH_MAX_MATCHES'], 10, exception: false)
    configured&.positive? ? configured : DEFAULT_MAX_MATCHES
  end

  def match_single_photo(photo, sorted_points)
    photo_ts = photo['timestamp']
    return nil unless photo_ts

    # Binary search for insertion point
    idx = sorted_points.bsearch_index { |p| p.timestamp > photo_ts } || sorted_points.length

    before_point = idx.positive? ? sorted_points[idx - 1] : nil
    after_point = idx < sorted_points.length ? sorted_points[idx] : nil

    # Try interpolation first
    if before_point && after_point
      gap = after_point.timestamp - before_point.timestamp
      if gap <= tolerance &&
         (photo_ts - before_point.timestamp) <= tolerance &&
         (after_point.timestamp - photo_ts) <= tolerance
        return build_interpolated_match(photo, photo_ts, before_point, after_point)
      end
    end

    # Fall back to nearest point within tolerance
    nearest = find_nearest_within_tolerance(photo_ts, before_point, after_point)
    return nil unless nearest

    build_nearest_match(photo, photo_ts, nearest)
  end

  def find_nearest_within_tolerance(photo_ts, before_point, after_point)
    candidates = []
    candidates << before_point if before_point && (photo_ts - before_point.timestamp).abs <= tolerance
    candidates << after_point if after_point && (after_point.timestamp - photo_ts).abs <= tolerance

    candidates.min_by { |p| (p.timestamp - photo_ts).abs }
  end

  def build_interpolated_match(photo, photo_ts, before_point, after_point)
    gap = after_point.timestamp - before_point.timestamp
    fraction = (photo_ts - before_point.timestamp).to_f / gap
    lat, lon = great_circle_interpolate(before_point, after_point, fraction)

    nearest_ts = fraction <= 0.5 ? before_point.timestamp : after_point.timestamp

    build_match(photo, photo_ts, lat, lon, (photo_ts - nearest_ts).abs, 'interpolated')
  end

  def great_circle_interpolate(before_point, after_point, fraction)
    from = spherical_vector(before_point.lat, before_point.lon)
    to = spherical_vector(after_point.lat, after_point.lon)
    angle = Math.acos(from.zip(to).sum { |left, right| left * right }.clamp(-1.0, 1.0))
    sine = Math.sin(angle)

    return [before_point.lat, before_point.lon] if angle.abs < Float::EPSILON
    return linear_interpolate(before_point, after_point, fraction) if sine.abs < Float::EPSILON

    from_weight = Math.sin((1 - fraction) * angle) / sine
    to_weight = Math.sin(fraction * angle) / sine
    x, y, z = from.zip(to).map { |left, right| (from_weight * left) + (to_weight * right) }

    [
      Math.atan2(z, Math.sqrt((x * x) + (y * y))) * 180 / Math::PI,
      Math.atan2(y, x) * 180 / Math::PI
    ]
  end

  def spherical_vector(latitude, longitude)
    lat = latitude * Math::PI / 180
    lon = longitude * Math::PI / 180

    [Math.cos(lat) * Math.cos(lon), Math.cos(lat) * Math.sin(lon), Math.sin(lat)]
  end

  def linear_interpolate(before_point, after_point, fraction)
    [
      before_point.lat + ((after_point.lat - before_point.lat) * fraction),
      before_point.lon + ((after_point.lon - before_point.lon) * fraction)
    ]
  end

  def build_nearest_match(photo, photo_ts, point)
    build_match(photo, photo_ts, point.lat, point.lon, (photo_ts - point.timestamp).abs, 'nearest')
  end

  def build_match(photo, photo_ts, lat, lon, time_delta, method)
    {
      immich_asset_id: photo['id'],
      filename: photo['originalFileName'],
      photo_timestamp: Time.at(photo_ts).utc.iso8601,
      time_delta_seconds: time_delta,
      latitude: lat.round(6),
      longitude: lon.round(6),
      match_method: method
    }
  end

  def parse_photo_timestamp(photo)
    time_str = photo['fileCreatedAt'] ||
               photo.dig('exifInfo', 'dateTimeOriginal') ||
               photo['localDateTime']
    return nil if time_str.blank?

    Time.parse(time_str).utc.to_i - recording_offset(photo)
  rescue ArgumentError
    nil
  end

  # Cameras stamp a video when recording stops but tag its GPS where it started.
  def recording_offset(photo)
    return 0 unless photo['type'] == 'VIDEO'

    hours, minutes, seconds = photo['duration'].to_s.split(':')
    return 0 unless seconds

    (hours.to_i * 3600) + (minutes.to_i * 60) + seconds.to_f.round
  end

  def error_result(message)
    { error: message, matches: [], total_without_geodata: 0, total_matched: 0 }
  end
end
