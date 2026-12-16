# frozen_string_literal: true

module Timeline
  # Elapsed time of spans that can overlap: a visit inside another one, a visit found during a
  # slow walk, two devices on the same trip. A span is a pair of times.
  module TimeSpans
    module_function

    def merge(spans)
      spans.select { |from, to| from < to }.sort_by(&:first).each_with_object([]) do |(from, to), merged|
        if merged.any? && from <= merged.last[1]
          merged.last[1] = [merged.last[1], to].max
        else
          merged << [from, to]
        end
      end
    end

    def seconds(spans)
      merge(spans).sum { |from, to| to - from }
    end

    # Stretches of the tracks recognised as movement. They win over a visit. A visit wins over
    # the rest of a track: tracks from before 1.22 run across stops, and a stop can lie in a gap
    # of the recording. A walk slow enough to be classified as stationary counts as the visit.
    def travel(track_ids)
      TrackSegment.where(track_id: track_ids).where.not(start_at: nil).where.not(end_at: nil)
                  .where.not(transportation_mode: DayAssembler::NON_MOVING_MODES)
                  .where('corrected_at IS NOT NULL OR confidence_score IS NULL OR confidence_score >= ?',
                         DayAssembler::CHIP_CONFIDENCE_MIN)
                  .pluck(:track_id, :start_at, :end_at)
                  .group_by(&:first).transform_values { |rows| rows.map { |_track_id, from, to| [from, to] } }
    end

    # Seconds of the spans that none of the taken spans covers.
    def seconds_outside(spans, taken)
      seconds(spans + taken) - seconds(taken)
    end

    def clip(spans, first, last)
      spans.map { |from, to| [[from, first].max, [to, last].min] }
    end
  end
end
