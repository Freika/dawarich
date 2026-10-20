# frozen_string_literal: true

# Restored archives carry tracks and points but not the points.track_id link,
# and tracks are restored before points. Re-links the restored points to the
# tracks created by this restore, then queues those tracks for map matching.
class Users::ImportData::TrackPoints
  TRACK_BATCH_SIZE = 500

  def initialize(user, since:)
    @user = user
    @since = since
  end

  def call
    restored_tracks.in_batches(of: TRACK_BATCH_SIZE) { |batch| link_points(batch.ids) }
    restored_tracks.find_each { |track| Tracks::MapMatching::Enqueuer.call(track) }
  end

  private

  attr_reader :user, :since

  def restored_tracks
    user.tracks.where(created_at: since..)
  end

  # A point on the boundary of two tracks goes to the earlier one.
  def link_points(track_ids)
    binds = { user_id: user.id, track_ids: }
    sql = Point.sanitize_sql_array([<<~SQL.squish, binds])
      UPDATE points SET track_id = matched.track_id
      FROM (
        SELECT DISTINCT ON (p.id) p.id AS point_id, t.id AS track_id
        FROM points p
        JOIN tracks t ON t.user_id = p.user_id
          AND p.timestamp BETWEEN EXTRACT(EPOCH FROM t.start_at)::bigint
                              AND EXTRACT(EPOCH FROM t.end_at)::bigint
        WHERE p.user_id = :user_id
          AND p.track_id IS NULL
          AND p.anomaly IS NOT TRUE
          AND t.id IN (:track_ids)
        ORDER BY p.id, t.start_at, t.id
      ) matched
      WHERE points.id = matched.point_id
    SQL
    Point.connection.exec_update(sql)
  end
end
