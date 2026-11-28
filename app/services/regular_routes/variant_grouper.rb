# frozen_string_literal: true

module RegularRoutes
  # Splits the trips of one route into variants: trips whose paths share the
  # same corridor. Greedy: the trip most others resemble seeds a variant and
  # takes every unassigned trip that resembles it; repeat until none are left.
  # `others` (trips compared with the candidates only) then join the group
  # whose seed they resemble most, or stand alone.
  # Returns arrays of ids, each starting with its seed.
  class VariantGrouper
    SAME_VARIANT_OVERLAP = 0.8

    def initialize(ids, overlaps, threshold: SAME_VARIANT_OVERLAP)
      @ids = ids
      @overlaps = overlaps
      @threshold = threshold
    end

    def call(others: [])
      left = ids.dup
      groups = []
      while left.any?
        seed = left.max_by { |id| [similar(id, left).size, left.sum { |other| overlap(id, other) }] }
        group = [seed] + similar(seed, left)
        left -= group
        groups << group
      end
      others.each { |id| join_best(groups, id) }
      groups
    end

    private

    attr_reader :ids, :overlaps, :threshold

    def join_best(groups, id)
      best = groups.max_by { |group| overlap(id, group.first) }
      if best && overlap(id, best.first) >= threshold
        best << id
      else
        groups << [id]
      end
    end

    def similar(id, candidates)
      candidates.select { |other| other != id && overlap(id, other) >= threshold }
    end

    def overlap(id, other)
      overlaps[[id, other]] || overlaps[[other, id]] || 0
    end
  end
end
