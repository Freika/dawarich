# frozen_string_literal: true

# Archive references only identify tracks created by this restore. Legacy
# archives contain no membership information, so leave those points unlinked.
class Users::ImportData::TrackPoints
  def initialize(user)
    @user = user
    @tracks = {}
  end

  def register(reference, track)
    return unless reference.is_a?(String) && reference.present? && track.user_id == @user.id

    # A duplicate reference is ambiguous even if both tracks belong to this user.
    @tracks[reference] = @tracks.key?(reference) ? nil : [track.id, track.start_at.to_i..track.end_at.to_i]
  end

  def resolve(point)
    return if point['anomaly']

    id, window = @tracks[point['track_reference']]
    id if window&.cover?(point['timestamp'].to_i)
  end

  def enqueue
    return unless MapMatching::Provider.enabled?

    @tracks.values.compact.map(&:first).each_slice(500) do |ids|
      @user.tracks.where(id: ids).find_each { |track| Tracks::MapMatching::Enqueuer.call(track) }
    end
  end
end
