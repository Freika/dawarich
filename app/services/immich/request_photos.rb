# frozen_string_literal: true

class Immich::RequestPhotos
  include DayBoundable

  attr_reader :user, :immich_api_base_url, :immich_api_key, :start_date, :end_date

  def initialize(user, start_date: '1970-01-01', end_date: nil, raise_on_connection_error: false)
    @user = user
    @immich_api_base_url = "#{user.safe_settings.immich_url}/api/search/metadata"
    @immich_api_key = user.safe_settings.immich_api_key
    @start_date = start_date
    @end_date = end_date
    @raise_on_connection_error = raise_on_connection_error
  end

  class LimitExceeded < StandardError; end

  PAGE_SIZE = 1000

  def call
    data = []
    success = each_page { |items| data.concat(items) }
    data if success
  end

  def each_page(max_pages: 10_000, max_response_bytes: nil)
    raise ArgumentError, I18n.t('services.immich.configuration.api_key_missing') if immich_api_key.blank?
    raise ArgumentError, I18n.t('services.immich.configuration.url_missing') if user.safe_settings.immich_url.blank?

    1.upto(max_pages) do |page|
      assets = fetch_page(page, max_response_bytes)
      return false unless assets

      items = assets['items']
      return false unless items.is_a?(Array)
      return true if items.empty?
      raise LimitExceeded if items.size > PAGE_SIZE

      visible = items.reject { |photo| photo['isArchived'] == true || photo['visibility'] == 'archive' }
      yield time_framed_data(visible)
      # Older Immich releases omit nextPage and signal completion with an empty page.
      return true if assets.key?('nextPage') && assets['nextPage'].blank?
    end

    raise LimitExceeded
  rescue Integrations::Transport::ResponseTooLarge
    raise LimitExceeded
  rescue *Photos::ConnectionErrors::HANDLED => e
    Rails.logger.error("Immich photo fetch failed: #{e.message}")
    raise if @raise_on_connection_error && Photos::ConnectionErrors.reportable?(e)

    false
  end

  private

  def fetch_page(page, max_response_bytes)
    response = Integrations::Transport.request(
      :post, immich_api_base_url,
      headers: headers, body: request_body(page).to_json, max_response_bytes:,
      skip_ssl_verification: user.safe_settings.immich_skip_ssl_verification
    )
    result = Immich::ResponseValidator.validate_and_parse(response)
    return result[:data]['assets'] if result[:success]

    Rails.logger.error("Immich photo fetch failed: #{result[:error]}")
    nil
  end

  def headers
    {
      'x-api-key' => immich_api_key,
      'accept' => 'application/json',
      'Content-Type' => 'application/json'
    }
  end

  def request_body(page)
    body = {
      takenAfter: normalize_date(start_date),
      size: PAGE_SIZE,
      page: page,
      order: 'asc',
      withExif: true,
      isArchived: false,
      visibility: 'timeline'
    }

    return body unless end_date

    body.merge(takenBefore: normalize_date(end_date, end_of_day: true))
  end

  def time_framed_data(data)
    start_time = parse_time(start_date)
    end_time = parse_time(end_date, end_of_day: true)
    return data unless start_time

    data.select do |photo|
      photo_time = parse_time(photo['fileCreatedAt'] || photo['localDateTime'])
      next false unless photo_time

      photo_time >= start_time && (end_time.nil? || photo_time <= end_time)
    end
  end

  def normalize_date(value, end_of_day: false)
    parsed = parse_time(value, end_of_day: end_of_day)
    parsed ? parsed.iso8601 : value
  end

  # A bare date names a whole day in the application time zone, so both bounds
  # written that way are read in that zone before the shift to UTC, and an end
  # bound reaches the day's last instant.
  def parse_time(value, end_of_day: false)
    return if value.blank?

    if date_only?(value)
      day = Time.zone.parse(value.to_s)
      return (end_of_day ? day.end_of_day : day).utc
    end

    Time.parse(value.to_s).utc
  rescue ArgumentError, TypeError
    nil
  end
end
