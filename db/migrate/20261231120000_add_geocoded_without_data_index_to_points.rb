# frozen_string_literal: true

class AddGeocodedWithoutDataIndexToPoints < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEX = 'index_points_on_user_id_geocoded_without_data'

  # StatsQuery#cached_points_geocoded_stats counts a user's points that were
  # reverse geocoded but got no place data. No index covered that filter, so
  # every cache miss read the whole points table across all users. The matching
  # rows are rare, so this partial index stays small.
  def up
    # IF NOT EXISTS alone would skip an invalid index left by an interrupted build.
    if index_exists?(:points, :user_id, name: INDEX, valid: false)
      remove_index :points, name: INDEX, algorithm: :concurrently
    end

    add_index :points, :user_id,
              name: INDEX,
              where: 'reverse_geocoded_at IS NOT NULL AND city IS NULL AND country_name IS NULL ' \
                     'AND country IS NULL AND country_id IS NULL',
              algorithm: :concurrently,
              if_not_exists: true
  end

  def down
    remove_index :points, name: INDEX, algorithm: :concurrently, if_exists: true
  end
end
