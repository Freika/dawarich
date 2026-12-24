# frozen_string_literal: true

module MapMatching
  module Valhalla
    # trace_attributes encodes latitude first, using signed deltas in millionths of a degree.
    module Polyline
      def self.decode(shape)
        invalid! unless shape.is_a?(String)
        bytes = shape.each_byte
        lat = lon = 0
        coordinates = []
        loop do
          bytes.peek
          lat += delta(bytes)
          lon += delta(bytes)
          coordinates << [lon / 1e6, lat / 1e6]
        end
        invalid! if coordinates.size < 2
        coordinates
      end

      def self.delta(bytes)
        value = 0
        6.times do |index|
          byte = bytes.next - 63
          invalid! unless byte.between?(0, 63)

          value |= (byte & 31) << (5 * index)
          return value.odd? ? ~(value >> 1) : value >> 1 if byte < 32
        end
        invalid!
      rescue StopIteration
        invalid!
      end

      def self.invalid!
        raise Atlas::Client::MalformedResponse.new('Invalid Valhalla shape', code: 'malformed_response')
      end
    end
  end
end
