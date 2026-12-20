# frozen_string_literal: true

module Trips
  class MergesController < ApplicationController
    before_action :authenticate_user!, :authenticate_active_user!

    def new
      @trips = Detection::Merge.eligible(current_user).order(started_at: :desc, id: :desc)
                               .select(:id, :name, :started_at, :ended_at)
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
