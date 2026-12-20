# frozen_string_literal: true

module Trips
  class MergesController < ApplicationController
    before_action :authenticate_user!, :authenticate_active_user!

    def new
      groups = Detection::Merge.groups(current_user)
      return redirect_to(trips_path) if groups.empty?

      trips = Detection::Merge.eligible(current_user).where(id: groups.flatten)
                              .select(:id, :name, :started_at, :ended_at).index_by(&:id)
      @trip_groups = groups.map { |ids| trips.values_at(*ids).compact }
    end

    def create
      trip = Detection::Merge.new(current_user, params[:trip_ids]).call
      if trip
        redirect_to trip_path(trip), notice: t('trip_detection.merge.success'), status: :see_other
      else
        redirect_to merge_trips_path, alert: t('trip_detection.merge.invalid'), status: :see_other
      end
    end
  end
end
