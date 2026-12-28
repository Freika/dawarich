# frozen_string_literal: true

# Reconcile provisional assignments while the caller holds the user's
# generation lock. The following generation pass claims the released
# route points, leaving the intervening stationary fixes unassigned.
class Tracks::StopReconciler
  def initialize(user, from, to)
    @user = user
    @from = from
    @to = to
  end

  # A break starts a new segment. The first point of a departure can
  # itself be a break. Only a break *inside* a track invalidates its
  # suffix. Release it before SQL filters owned fixes so a walk found
  # inside a provisional stay can be rebuilt in the same pass.
  def call(break_ids)
    return if break_ids.empty?

    candidates = user.points.where(id: break_ids).where.not(track_id: nil)
                     .joins(:track).where('points.timestamp > EXTRACT(EPOCH FROM tracks.start_at)')
                     .distinct.select(:track_id)
    user.tracks.where(id: candidates, start_at: Time.zone.at(from).., end_at: ..Time.zone.at(to))
        .find_each do |track|
      release_suffix(track) do |ids|
        cut = ids.each_index.find { |index| index.positive? && break_ids.include?(ids[index]) }
        ids.drop(cut).reverse if cut
      end
    end
  end

  # Preserve the journey id. Only remove the provisional track when
  # there are too few route points left for a path. GPS fixes survive.
  def release_suffix(track, suffix_ids = nil)
    version = track.lock_version
    track.with_lock(requires_new: true) do
      next if track.lock_version != version || track.import_id
      next if track.shared_links.exists? || track.track_segments.manually_corrected.exists?
      next if track.points.where('import_id IS NOT NULL OR external_track_id IS NOT NULL').exists?

      rows = track.points.order(:id).lock.pluck(:timestamp, :id).sort.reverse
      suffix_ids ||= yield rows.reverse.map(&:last)
      next unless suffix_ids && rows.take(suffix_ids.size).map(&:last) == suffix_ids

      if rows.size - suffix_ids.size >= 2
        end_at = Time.zone.at(rows[suffix_ids.size].first)
        Tracks::TrackExtender.new(user, track).trim_end(suffix_ids, end_at)
      elsif track.start_at.to_i >= from && track.created_at.to_i >= from
        track.destroy!
      end
    end
  rescue ActiveRecord::RecordNotFound
    nil
  rescue ActiveRecord::RecordNotDestroyed, ActiveRecord::StaleObjectError, ActiveRecord::RecordNotUnique => e
    ExceptionReporter.call(e, "Failed to release provisional track #{track.id}")
    nil
  end

  private

  attr_reader :user, :from, :to
end
