# frozen_string_literal: true

module Trips
  class CalendarPage
    PER_PAGE = 90

    def self.call(trip, timezone:, page: nil)
      first = trip.started_at.in_time_zone(timezone).to_date
      last = trip.ended_at.in_time_zone(timezone).to_date
      count = [(last - first).to_i + 1, 0].max
      pages = [(count - 1).div(PER_PAGE) + 1, 1].max
      number = page.to_s.match?(/\A[1-9]\d{0,7}\z/) ? page.to_i.clamp(1, pages) : 1
      offset = (number - 1) * PER_PAGE

      # Slice before enumerating, even for trips with years of empty days.
      start_date = first + offset
      dates = (start_date..[start_date + PER_PAGE - 1, last].min).to_a
      Kaminari.paginate_array(dates, limit: PER_PAGE, offset: offset, total_count: count)
    end
  end
end
