# frozen_string_literal: true

class CreatePlaceDuplicateDismissals < ActiveRecord::Migration[8.1]
  def up
    create_table :place_duplicate_dismissals, if_not_exists: true do |t|
      t.bigint :user_id, null: false
      t.string :group_key, null: false, limit: 64
      t.timestamps
    end

    add_index :place_duplicate_dismissals, %i[user_id group_key], unique: true, if_not_exists: true
    add_foreign_key :place_duplicate_dismissals, :users, on_delete: :cascade, if_not_exists: true
  end

  def down
    drop_table :place_duplicate_dismissals, if_exists: true
  end
end
