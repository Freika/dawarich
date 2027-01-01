# frozen_string_literal: true

module Visits
  class FindInTime
    def initialize(user, params)
      @user = user
      @start_at = parse_time(params[:start_at])
      @end_at = parse_time(params[:end_at])
      raise Visits::InvalidTimeRange if @start_at > @end_at
    end

    def call
      # Overlap, not start time: an overnight visit that began before the
      # range is still going on inside it and must render on its end day,
      # matching the Timeline drawer.
      user.scoped_visits
          .includes(:area, place: :legacy_area_place_mappings)
          .overlapping(start_at, end_at)
          .order(started_at: :asc)
    end

    private

    attr_reader :user, :start_at, :end_at

    def parse_time(time_string)
      Visits::TimeValue.parse(time_string) || raise(Visits::InvalidTimeRange)
    end
  end
end
