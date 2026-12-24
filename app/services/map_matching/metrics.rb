# frozen_string_literal: true

module MapMatching
  module Metrics
    module_function

    def published(status, segments)
      group.tracks_total.increment({ status: status.to_s })
      Array(segments).each do |segment|
        segment = segment.to_h.symbolize_keys
        group.segments_total.increment(
          { atlas_mode: segment[:atlas_mode] || 'none', result: segment[:result].to_s,
            reason: Array(segment[:reasons]).first || 'none' }
        )
      end
    end

    def atlas_request(atlas_mode, point_count)
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      tags = { atlas_mode: atlas_mode.to_s }
      group.segment_point_count.measure(tags, point_count)
      yield
    rescue Atlas::Client::Error => e
      group.atlas_errors_total.increment({ code: e.code.to_s })
      raise
    ensure
      group.request_duration_seconds.measure(tags, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at)
    end

    def group
      Yabeda.dawarich_map_matching
    end
  end
end
