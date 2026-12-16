# frozen_string_literal: true

module Points::Coordinates
  # The geographic adapter wraps longitude and clamps latitude on cast.
  # Check the original point before that can turn bad input into a real location.
  NUMBER = /[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+)?/
  POINT = /\A\s*(?:SRID=4326;)?POINT\s*\(\s*(#{NUMBER})\s+(#{NUMBER})\s*\)\s*\z/i

  def self.valid?(longitude, latitude)
    lon = Float(longitude, exception: false)
    lat = Float(latitude, exception: false)
    lon&.finite? && lat&.finite? && lon.between?(-180, 180) && lat.between?(-90, 90)
  end

  def self.valid_lonlat?(value, exclude_null_island: false)
    match = POINT.match(value.to_s)
    return false unless match && valid?(match[1], match[2])

    !exclude_null_island || !Points::NullIsland.coordinates?(match[1], match[2])
  end
end
