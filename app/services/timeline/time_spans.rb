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

    def clip(spans, first, last)
      spans.map { |from, to| [[from, first].max, [to, last].min] }
    end
  end
end
