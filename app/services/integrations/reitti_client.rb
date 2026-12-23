# frozen_string_literal: true

class Integrations::ReittiClient < Integrations::LocationClient
  def initialize(settings)
    super(settings.fetch('reitti_url'), 'X-API-TOKEN' => settings.fetch('reitti_api_key'))
    @device = settings['reitti_device'].presence
    @start = settings['reitti_history_start']
  end

  def months
    months_since(Date.iso8601(@start))
  end

  # Reitti accepts calendar dates at UTC midnight. Limit each response to a
  # day, then trim the boundary days to the exact requested interval.
  def each_batch(from, to)
    return if from >= to

    Time.at(from).utc.to_date.upto(Time.at(to - 1).utc.to_date) do |date|
      midnight = date.to_time(:utc).to_i
      window = [from, midnight].max...[to, midnight + 86_400].min
      yield features(date).select { |feature| window.cover?(timestamp(feature)) }
    end
  end

  def point(feature)
    return unless feature.is_a?(Hash) && feature['geometry'].is_a?(Hash) && feature['geometry']['type'] == 'Point'

    values = feature['geometry']['coordinates']
    return unless values.is_a?(Array)

    coords = coordinates(values[1], values[0], timestamp(feature))
    return unless coords

    properties = feature['properties']
    device = properties['device'] || @device
    point_attributes(coords, ['reitti', device].compact.join('-'), feature,
                     accuracy: properties['accuracy'], altitude: properties['elevation'] || values[2])
  end

  private

  def timestamp(feature)
    return unless feature.is_a?(Hash) && feature['properties'].is_a?(Hash)

    epoch(feature['properties']['timestamp'])
  end

  def check_connection
    features(Time.current.utc.to_date)
  end

  def features(date)
    body = get('/api/v1/geojson/export', start: date.iso8601, end: date.next_day.iso8601, device: @device)
    raise Error, 'Invalid Reitti GeoJSON' unless body['type'] == 'FeatureCollection' && body['features'].is_a?(Array)

    body['features']
  end
end
