# frozen_string_literal: true

module Timeline
  # Minutes spent at any visit, per local day. Imported visits can nest (a shop
  # inside a shopping centre), so time covered by several visits counts once.
  module VisitCoverage
    module_function

    def minutes_by_day(visits, timezone)
      tz = timezone.presence || 'UTC'

      merge(visits).each_with_object(Hash.new(0.0)) do |(started_at, ended_at), minutes|
        TrackDayShares.shares_between(started_at, ended_at, tz).each do |day, fraction|
          minutes[day] += (ended_at - started_at) * fraction / 60.0
        end
      end
    end

    def merge(visits)
      visits.map { |visit| [visit.started_at, visit.ended_at] }.sort.each_with_object([]) do |(from, to), merged|
        if merged.any? && from <= merged.last[1]
          merged.last[1] = [merged.last[1], to].max
        else
          merged << [from, to]
        end
      end
    end
  end
end
