# frozen_string_literal: true

class AddMapMatchingToTracks < ActiveRecord::Migration[8.0]
  def up
    add_column :tracks, :matched_path, :geometry,
               if_not_exists: true, limit: { type: 'multi_line_string', srid: 4326 }
    add_column :tracks, :map_matching_status, :integer, if_not_exists: true
    add_column :tracks, :map_matching_input_digest, :string, if_not_exists: true
    add_column :tracks, :map_matching_data, :jsonb, if_not_exists: true, null: false, default: {}
    add_column :tracks, :map_matched_at, :datetime, if_not_exists: true
  end

  def down
    %i[map_matched_at map_matching_data map_matching_input_digest map_matching_status matched_path].each do |column|
      remove_column :tracks, column, if_exists: true
    end
  end
end
