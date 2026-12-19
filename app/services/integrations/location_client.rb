# frozen_string_literal: true

class Integrations::LocationClient
  class Error < StandardError; end

  def initialize(url, headers = {})
    @url = url
    @headers = headers
    @latest_allowed = 1.day.from_now.to_i
  end

  def test
    check_connection
    { success: true }
  rescue Integrations::Transport::Error => e
    { success: false, reason: e.certificate? ? 'certificate' : 'unreachable' }
  rescue Error
    { success: false, reason: 'check_settings' }
  end

  private

  def get(path, **query)
    response = Integrations::Transport.request(:get, "#{@url}#{path}", headers: @headers, query:)
    raise Error, "Location API HTTP #{response.code}" unless response.success?

    body = JSON.parse(response.body)
    raise Error, 'Invalid location response' unless body.is_a?(Hash) && !body.key?('error')

    body
  rescue JSON::ParserError
    raise Error, 'Invalid location JSON', cause: nil
  end

  def months_since(date)
    today = Time.current.utc.to_date
    raise Error, 'Invalid history start' unless date.between?(Date.new(1970), today)

    dates = []
    while date <= today
      dates << date.iso8601
      date = date.next_month.beginning_of_month
    end
    dates
  end

  def epoch(value)
    Time.iso8601(value.to_s).to_i
  rescue ArgumentError
    nil
  end

  def coordinates(lat, lon, timestamp)
    lat = Float(lat, exception: false)
    lon = Float(lon, exception: false)
    return unless lat&.between?(-90, 90) && lon&.between?(-180, 180)
    return unless timestamp&.between?(1, @latest_allowed)
    return if Points::NullIsland.coordinates?(lon, lat)

    [lat, lon, timestamp]
  end

  def point_attributes(coords, tracker, raw, accuracy:, altitude:)
    lat, lon, timestamp = coords
    attrs = { lonlat: "POINT(#{lon} #{lat})", timestamp:, tracker_id: tracker,
              accuracy: Float(accuracy, exception: false), altitude: Float(altitude, exception: false), raw_data: raw }
    attrs[:altitude_decimal] = attrs[:altitude] if Point.altitude_decimal_supported?
    attrs
  end
end
