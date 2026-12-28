# frozen_string_literal: true

module MapMatching
  module Valhalla
    class Client < Atlas::Client
      ATTRIBUTES = %w[shape edge.begin_shape_index edge.end_shape_index node.elapsed_time
                      matched.type matched.edge_index matched.begin_route_discontinuity
                      matched.end_route_discontinuity].freeze

      def initialize(base_url: DawarichSettings.valhalla_url)
        super(base_url:)
      end

      def health
        actions = status['available_actions']
        ready = status['has_tiles'] != false && (actions.nil? || Array(actions).include?('trace_attributes'))
        { status: 'ok', routing: ready ? 'up' : 'down' }
      end

      def version
        { version: status['version'], revision: status['tileset_last_modified']&.to_s }
      end

      def map_match(shape:, mode:)
        payload = request(:post, '/trace_attributes', body: {
                            shape:, costing: mode, shape_match: 'map_snap', shape_format: 'polyline6',
                            filters: { action: 'include', attributes: ATTRIBUTES }
                          })
        points = payload['matched_points']
        malformed! unless points.is_a?(Array) && points.size == shape.size &&
                          points.all? { |p| p.is_a?(Hash) && %w[matched interpolated unmatched].include?(p['type']) }

        lines = split_paths(payload, points)
        geometry = if lines.one?
                     { 'type' => 'LineString', 'coordinates' => lines.first }
                   else
                     { 'type' => 'MultiLineString', 'coordinates' => lines }
                   end
        Result.new(geometry:, stats: points.pluck('type').tally.merge('segments' => lines.size), meta: {})
      end

      private

      def status
        @status ||= request(:get, '/status').tap do |data|
          malformed! unless data['version'].is_a?(String) && data['version'].present?
        end
      end

      # Valhalla encodes disconnected paths in a single polyline. Never draw the
      # jump between edge ranges, even when the second path takes longer.
      def split_paths(payload, points)
        coords = Polyline.decode(payload['shape'])
        edges = payload.fetch('edges', [])
        malformed! unless edges.is_a?(Array)
        on_edge = ->(edge) { edge.is_a?(Integer) && edge.between?(0, edges.size - 1) }
        breaks = points.each_with_index.filter_map do |point, index|
          next unless point['begin_route_discontinuity'] || point['end_route_discontinuity']

          # Next to a gap, Valhalla can return a matched point without an edge
          # (edge_index 2^64-1). Its neighbour on the same side has the edge.
          same_side = point['begin_route_discontinuity'] ? points[0..index].reverse : points[index..]
          edge = same_side.pluck('edge_index').find(&on_edge)
          next if edge.nil?

          point['begin_route_discontinuity'] ? edge : edge - 1
        end.to_set
        return [coords] if edges.empty? && breaks.empty?

        ranges = []
        previous_time = nil
        edges.each_with_index do |edge, index|
          malformed! unless edge.is_a?(Hash)
          first, last = edge.values_at('begin_shape_index', 'end_shape_index')
          malformed! unless first.is_a?(Integer) && last.is_a?(Integer) && first.between?(0, last) && last < coords.size

          elapsed = edge['end_node'].is_a?(Hash) ? edge['end_node']['elapsed_time'] : nil
          reset = elapsed.is_a?(Numeric) && previous_time.is_a?(Numeric) && elapsed < previous_time
          if ranges.empty? || first != ranges.last.last || reset || breaks.include?(index - 1)
            ranges << [first, last]
          else
            ranges.last[1] = last
          end
          previous_time = elapsed
        end
        malformed! if ranges.empty?
        ranges.map { |first, last| coords[first..last] }
      end
    end
  end
end
