# frozen_string_literal: true

module MapMatching
  class QualityPolicy
    VERSION = 2
    MIN_COVERAGE = 0.35
    MAX_DETOUR = 2.5
    MAX_GAP = 0.10

    Decision = Data.define(:accepted, :reasons) do
      def accepted?
        accepted
      end
    end

    def self.call(geometry:, stats:, input_point_count:, original: nil)
      new(geometry:, stats:, input_point_count:, original:).call
    end

    def initialize(geometry:, stats:, input_point_count:, original: nil)
      @geometry = geometry
      @original = original
      @stats = stats
      @input_point_count = input_point_count
    end

    def call
      reasons = []
      reasons << 'invalid_geometry' unless valid_geometry?
      reasons << 'no_matched_points' unless matched_points.positive?
      reasons << 'invalid_input_point_count' unless input_point_count.to_i >= 2

      check_distances(reasons) if reasons.empty? && original.present?

      Decision.new(accepted: reasons.empty?, reasons:)
    end

    private

    attr_reader :geometry, :stats, :input_point_count, :original

    def check_distances(reasons)
      raw = length_meters(original)
      matched = lines.sum { |line| length_meters(line) }
      gaps = lines.each_cons(2).sum { |left, right| meters(left.last, right.first) }

      reasons << 'low_distance_coverage' if matched.zero? || (raw >= 500 && matched < raw * MIN_COVERAGE)
      reasons << 'excessive_detour' if matched > [raw * MAX_DETOUR, raw + 100].max
      reasons << 'disconnected_path' if gaps > [raw * MAX_GAP, 100].max
    end

    def length_meters(line)
      line.each_cons(2).sum { |from, to| meters(from, to) }
    end

    def meters(from, to)
      GeoDistance.meters([from[1], from[0]], [to[1], to[0]])
    end

    def matched_points
      stats.fetch('matched', 0).to_i + stats.fetch('interpolated', 0).to_i
    end

    def lines
      case geometry['type']
      when 'LineString' then [geometry['coordinates']]
      when 'MultiLineString' then geometry['coordinates']
      end
    end

    def valid_geometry?
      return false unless geometry.is_a?(Hash)

      lines.is_a?(Array) && lines.present? && lines.all? do |line|
        line.is_a?(Array) && line.size >= 2 && line.all? { |coordinate| valid_coordinate?(coordinate) }
      end
    end

    def valid_coordinate?(coordinate)
      coordinate.is_a?(Array) && coordinate.size >= 2 &&
        coordinate.first(2).all? { |value| value.is_a?(Numeric) && value.finite? } &&
        coordinate[0].between?(-180, 180) && coordinate[1].between?(-90, 90)
    end
  end
end
