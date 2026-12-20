# frozen_string_literal: true

class Integrations::GeoPulseClient < Integrations::LocationClient
  PAGE_SIZE = 1_000

  def initialize(settings)
    super(settings.fetch('geopulse_url'), 'X-API-Key' => settings.fetch('geopulse_api_key'))
  end

  def months
    first = page(1, size: 1)['items'].first
    return [] unless first

    timestamp = first.is_a?(Hash) && epoch(first['timestamp'])
    raise Error, 'Missing first GeoPulse timestamp' unless timestamp

    months_since(Time.at(timestamp).utc.to_date.beginning_of_month)
  end

  def each_batch(from, to)
    number = 1
    loop do
      body = page(number, from: Time.at(from).utc.iso8601, to: Time.at(to).utc.iso8601)
      rows = body['items'].select do |row|
        row.is_a?(Hash) && (from...to).cover?(epoch(row['timestamp']))
      end
      yield rows
      break if number >= body['totalPages']
      raise Error, 'Empty GeoPulse page' if body['items'].empty?

      number += 1
    end
  end

  def point(row)
    return unless row.is_a?(Hash) && row['coordinates'].is_a?(Hash)

    coords = coordinates(row['coordinates']['lat'], row['coordinates']['lng'], epoch(row['timestamp']))
    return unless coords

    attrs = point_attributes(coords, 'geopulse', row, accuracy: row['accuracy'], altitude: row['altitude'])
    speed = Float(row['velocity'], exception: false)
    attrs.merge(battery: Float(row['battery'], exception: false)&.to_i, velocity: speed && speed / 3.6)
  end

  private

  def check_connection
    page(1, size: 1)
  end

  def page(number, size: PAGE_SIZE, **query)
    body = get('/api/v1/gps/points', **query, page: number, size:, sortBy: 'timestamp', sortDirection: 'asc')
    unless body['items'].is_a?(Array) && body['page'] == number && body['totalPages'].is_a?(Integer)
      raise Error, 'Invalid GeoPulse page'
    end

    body
  end
end
