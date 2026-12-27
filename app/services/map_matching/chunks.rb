# frozen_string_literal: true

module MapMatching
  # Each edge belongs to one request. Adjacent requests share the point at
  # their boundary so a retry can resume without omitting an edge.
  module Chunks
    MAX_POINTS = 10_000
    MAX_METERS = 150_000

    def self.call(input)
      input.portions.flat_map { |portion| portion.eligible? ? split(portion) : [portion] }
    end

    def self.split(portion)
      chunks = []
      start = 0
      distance = 0
      portion.points.each_cons(2).with_index do |(from, to), index|
        edge = GeoDistance.meters([from.lat, from.lon], [to.lat, to.lon])
        if index > start && (index - start + 1 >= MAX_POINTS || distance + edge > MAX_METERS)
          chunks << slice(portion, start, index)
          start = index
          distance = 0
        end
        # No intermediate GPS fix is available to split a single oversized edge.
        if edge > MAX_METERS
          chunks << slice(portion, index, index + 1).with(atlas_mode: nil)
          start = index + 1
        else
          distance += edge
        end
      end
      chunks << slice(portion, start, portion.points.size - 1) if start < portion.points.size - 1
      chunks
    end

    def self.slice(portion, first, last)
      portion.with(points: portion.points[first..last], start_index: portion.start_index + first,
                   end_index: portion.start_index + last)
    end
  end
end
