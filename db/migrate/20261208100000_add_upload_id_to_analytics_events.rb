# frozen_string_literal: true

# The upload an import-funnel event belongs to (archive_import_id, or the
# import's own id for a single file). Kept out of properties, which are sent
# to Rybbit as they are; Rybbit only gets an opaque token of it.
class AddUploadIdToAnalyticsEvents < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :analytics_events, :upload_id, :bigint, if_not_exists: true
    add_index :analytics_events, %i[user_id upload_id], where: 'upload_id IS NOT NULL',
                                                        algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :analytics_events, %i[user_id upload_id], algorithm: :concurrently, if_exists: true
    remove_column :analytics_events, :upload_id, if_exists: true
  end
end
