# frozen_string_literal: true

# Before 1.26.0, editing a visit's start or end kept its old duration (#4116),
# so Timeline showed the wrong minutes. Visits whose stored duration is off by
# more than a minute get the whole minutes between their times again; a one
# minute difference is rounding by detection or merging and stays.
class RecalculateEditedVisitDurations < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      UPDATE visits
      SET duration = FLOOR(EXTRACT(EPOCH FROM (ended_at - started_at)) / 60)::integer
      WHERE ended_at > started_at
        AND ABS(duration - FLOOR(EXTRACT(EPOCH FROM (ended_at - started_at)) / 60)) > 1
    SQL
  end

  # The old durations were wrong; there is nothing to restore.
  def down; end
end
