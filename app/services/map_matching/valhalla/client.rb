# frozen_string_literal: true

module MapMatching
  module Valhalla
    class Client < Atlas::Client
      NO_EDGE = (2**64) - 1
      ATTRIBUTES = %w[shape edge.begin_shape_index edge.end_shape_index node.elapsed_time
                      matched.point matched.type matched.edge_index matched.begin_route_discontinuity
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

      # A matched fix next to a gap can have NO_EDGE. Only look toward
      # its own route, stopping at either boundary of that route.
      def resolve_discontinuity_edge!(points, index, count, step)
        boundaries = %w[end_route_discontinuity begin_route_discontinuity]
        entering, leaving = step.positive? ? boundaries : boundaries.reverse
        unresolved = []
        loop do
          point = points.fetch(index)
          edge = point['edge_index']
          if edge.is_a?(Integer) && edge.between?(0, count - 1)
            unresolved.each { |i| points[i] = points[i].merge('edge_index' => edge) }
            return edge
          end

          malformed! unless edge.eql?(NO_EDGE) && !point[leaving]
          unresolved << index
          index += step
          malformed! unless index.between?(0, points.size - 1) && !points[index][entering]
        end
      end

      def route_breaks!(points, count)
        breaks = Set.new
        shared = {}
        previous = nil
        last_cut = -1
        points.each_with_index do |point, index|
          if point['end_route_discontinuity']
            first = resolve_discontinuity_edge!(points, index, count, 1)
            malformed! if previous && first < previous
            shared[first] = [] if first == previous
            breaks << (first - 1)
          end

          edge = point['edge_index']
          if edge.is_a?(Integer) && edge.between?(0, count - 1)
            malformed! if edge < last_cut
            shared[edge] = [] if edge == last_cut
            previous = edge
          end

          next unless point['begin_route_discontinuity']

          last_cut = resolve_discontinuity_edge!(points, index, count, -1)
          breaks << last_cut
        end
        shared.each_key { |edge| breaks.merge([edge - 1, edge]) }
        [breaks, shared]
      end

      # Older Valhalla versions collapse repeat visits to an edge into one shape.
      # Use only consecutive snapped fixes on each side. A lone fix makes no line.
      def split_shared_edges(points, shared)
        runs = points.chunk_while do |left, right|
          !left['begin_route_discontinuity'] && !right['end_route_discontinuity'] &&
            left['edge_index'] == right['edge_index'] && snapped?(left) && snapped?(right)
        end
        runs.each do |run|
          visits = shared[run.first['edge_index']]
          next unless visits && run.size >= 2

          visits << run.map { |point| point.values_at('lon', 'lat') }
        end
      end

      def snapped?(point)
        point['type'] != 'unmatched' && point['lon'].is_a?(Numeric) && point['lat'].is_a?(Numeric)
      end

      # Valhalla encodes disconnected paths in a single polyline. Never draw the
      # jump between edge ranges, even when the second path takes longer.
      def split_paths(payload, points)
        coords = Polyline.decode(payload['shape'])
        edges = payload.fetch('edges', [])
        malformed! unless edges.is_a?(Array)
        # Keep resolved indices for grouping without changing the provider's response.
        points = points.dup
        breaks, shared = route_breaks!(points, edges.size)
        split_shared_edges(points, shared) unless shared.empty?
        return [coords] if edges.empty? && breaks.empty?

        ranges = []
        previous_time = nil
        edges.each_with_index do |edge, index|
          malformed! unless edge.is_a?(Hash)
          first, last = edge.values_at('begin_shape_index', 'end_shape_index')
          malformed! unless first.is_a?(Integer) && last.is_a?(Integer) && first.between?(0, last) && last < coords.size

          elapsed = edge['end_node'].is_a?(Hash) ? edge['end_node']['elapsed_time'] : nil
          reset = elapsed.is_a?(Numeric) && previous_time.is_a?(Numeric) && elapsed < previous_time
          if ranges.empty? || first != ranges.last[1] || reset || breaks.include?(index - 1)
            ranges << [first, last, index]
          else
            ranges.last[1] = last
          end
          previous_time = elapsed
        end
        malformed! if ranges.empty?
        ranges.flat_map { |first, last, index| shared.fetch(index) { [coords[first..last]] } }
      end
    end
  end
end
