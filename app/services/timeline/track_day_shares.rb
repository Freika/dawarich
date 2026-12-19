# frozen_string_literal: true

module Timeline
  module TrackDayShares
    module_function

    def shares_for(track, timezone)
      shares_between(track.start_at, track.end_at, timezone)
    end

    def shares_between(start_at, end_at, timezone)
      tz = timezone.presence || 'UTC'
      start_local = start_at.in_time_zone(tz)
      end_local = end_at.in_time_zone(tz)

      total = (end_local - start_local).to_f
      return { start_local.to_date => 1.0 } if total <= 0

      shares = {}
      cursor = start_local
      while cursor < end_local
        boundary = [(cursor.to_date + 1).in_time_zone(tz), end_local].min
        shares[cursor.to_date] = (boundary - cursor).to_f / total
        cursor = boundary
      end
      shares
    end
  end
end
