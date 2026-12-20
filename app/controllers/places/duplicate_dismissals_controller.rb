# frozen_string_literal: true

module Places
  class DuplicateDismissalsController < ApplicationController
    before_action :authenticate_user!

    def create
      # Check the whole group again. A stale page must not hide a changed group.
      group = PossibleDuplicates.new(user: current_user).call.find { |cluster| cluster.key == params[:group_key] }
      current_user.place_duplicate_dismissals.find_or_create_by!(group_key: group.key) if group
      redirect_to places_path(view: 'duplicates'), status: :see_other
    end

    def destroy
      current_user.place_duplicate_dismissals.delete_by(id: params[:id])
      redirect_to places_path(view: 'duplicates'), status: :see_other
    end
  end
end
