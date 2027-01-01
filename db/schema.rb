# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_31_120000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"
  enable_extension "pgcrypto"
  enable_extension "postgis"

  create_table "achievement_city_selections", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "share_mosaic", default: false, null: false
    t.string "territory_code", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "territory_code"], name: "idx_on_user_id_territory_code_46cc3a7670", unique: true
    t.index ["user_id"], name: "index_achievement_city_selections_on_user_id"
  end

  create_table "achievement_collectible_events", force: :cascade do |t|
    t.bigint "collectible_id", null: false
    t.datetime "created_at", null: false
    t.string "kind", null: false
    t.integer "level", null: false
    t.datetime "occurred_at", null: false
    t.datetime "updated_at", null: false
    t.index ["collectible_id", "level"], name: "index_achievement_collectible_first_earn", unique: true, where: "((kind)::text = 'earned'::text)"
    t.index ["collectible_id"], name: "index_achievement_collectible_events_on_collectible_id"
  end

  create_table "achievement_collectibles", force: :cascade do |t|
    t.bigint "city_selection_id"
    t.datetime "created_at", null: false
    t.jsonb "data", default: {}, null: false
    t.datetime "earned_at"
    t.integer "level", default: 0, null: false
    t.datetime "revoked_at"
    t.integer "rule_version", default: 1, null: false
    t.bigint "selection_id"
    t.string "series", null: false
    t.boolean "sharing_enabled", default: false, null: false
    t.uuid "sharing_uuid"
    t.string "subject_key", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["city_selection_id"], name: "index_achievement_collectibles_on_city_selection_id"
    t.index ["selection_id"], name: "index_achievement_collectibles_on_selection_id"
    t.index ["sharing_uuid"], name: "index_achievement_collectibles_on_sharing_uuid", unique: true
    t.index ["user_id", "series", "subject_key"], name: "index_achievement_collectibles_on_owner_series_subject", unique: true
    t.index ["user_id"], name: "index_achievement_collectibles_on_user_id"
  end

  create_table "achievement_collection_states", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "failed_at"
    t.string "privacy_fingerprint"
    t.bigint "published_dataset_id"
    t.bigint "published_revision", default: 0, null: false
    t.datetime "requested_at"
    t.bigint "revision", default: 1, null: false
    t.string "timezone_version"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_achievement_collection_states_on_user_id", unique: true
  end

  create_table "achievement_progresses", force: :cascade do |t|
    t.string "achievement_key", null: false
    t.datetime "created_at", null: false
    t.boolean "sharing_enabled", default: false, null: false
    t.string "sharing_uuid"
    t.jsonb "state", default: {}, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["sharing_uuid"], name: "index_achievement_progresses_on_sharing_uuid", unique: true
    t.index ["user_id", "achievement_key"], name: "index_achievement_progresses_on_user_id_and_achievement_key", unique: true
  end

  create_table "achievement_selections", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "place_id", null: false
    t.string "timezone"
    t.decimal "timezone_latitude", precision: 10, scale: 7
    t.decimal "timezone_longitude", precision: 10, scale: 7
    t.string "timezone_source"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["place_id"], name: "index_achievement_selections_on_place_id"
    t.index ["user_id", "place_id"], name: "index_achievement_selections_on_user_id_and_place_id", unique: true
    t.index ["user_id"], name: "index_achievement_selections_on_user_id"
  end

  create_table "achievement_unlock_events", force: :cascade do |t|
    t.string "claim_token"
    t.datetime "claimed_at"
    t.datetime "created_at", null: false
    t.string "key", null: false
    t.string "kind", null: false
    t.datetime "seen_at"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "id"], name: "index_achievement_unlock_events_pending", where: "(seen_at IS NULL)"
    t.index ["user_id", "kind", "key"], name: "index_achievement_unlock_events_on_user_kind_key", unique: true
    t.index ["user_id"], name: "index_achievement_unlock_events_on_user_id"
  end

  create_table "action_text_rich_texts", force: :cascade do |t|
    t.text "body"
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.datetime "updated_at", null: false
    t.index ["record_type", "record_id", "name"], name: "index_action_text_rich_texts_uniqueness", unique: true
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "analytics_events", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "event", null: false
    t.string "dedup_key", null: false
    t.jsonb "properties", default: {}, null: false
    t.datetime "delivered_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "upload_id"
    t.index ["dedup_key"], name: "index_analytics_events_on_dedup_key", unique: true
    t.index ["user_id", "upload_id"], name: "index_analytics_events_on_user_id_and_upload_id", where: "(upload_id IS NOT NULL)"
    t.index ["user_id"], name: "index_analytics_events_on_user_id"
  end

  create_table "areas", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.decimal "latitude", precision: 10, scale: 6, null: false
    t.decimal "longitude", precision: 10, scale: 6, null: false
    t.string "name", null: false
    t.integer "radius", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_areas_on_user_id"
  end

  create_table "countries", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.geometry "geom", limit: {srid: 4326, type: "multi_polygon"}
    t.string "iso_a2", null: false
    t.string "iso_a3", null: false
    t.string "name", null: false
    t.datetime "updated_at", null: false
    t.index ["geom"], name: "index_countries_on_geom", using: :gist
    t.index ["iso_a2"], name: "index_countries_on_iso_a2"
    t.index ["iso_a3"], name: "index_countries_on_iso_a3"
    t.index ["name"], name: "index_countries_on_name"
  end

  create_table "data_migrations", primary_key: "version", id: :string, force: :cascade do |t|
  end

  create_table "digests", force: :cascade do |t|
    t.jsonb "all_time_stats", default: {}
    t.datetime "created_at", null: false
    t.bigint "distance", default: 0, null: false
    t.jsonb "first_time_visits", default: {}
    t.bigint "flight_distance", default: 0, null: false
    t.integer "generation_status", default: 0, null: false
    t.integer "month"
    t.jsonb "monthly_distances", default: {}
    t.integer "period_type", default: 0, null: false
    t.datetime "sent_at"
    t.jsonb "sharing_settings", default: {}
    t.uuid "sharing_uuid"
    t.jsonb "time_spent_by_location", default: {}
    t.jsonb "toponyms", default: {}
    t.jsonb "travel_patterns", default: {}
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.integer "year", null: false
    t.jsonb "year_over_year", default: {}
    t.index ["period_type"], name: "index_digests_on_period_type"
    t.index ["sharing_uuid"], name: "index_digests_on_sharing_uuid", unique: true
    t.index ["user_id", "year", "month", "period_type"], name: "index_digests_on_user_year_month_period_type", unique: true
    t.index ["user_id", "year", "period_type"], name: "index_digests_on_user_year_period_type_monthless", unique: true, where: "(month IS NULL)"
    t.index ["user_id"], name: "index_digests_on_user_id"
    t.index ["year"], name: "index_digests_on_year"
  end

  create_table "disputed_areas", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.geometry "geom", limit: {srid: 4326, type: "geometry"}, null: false
    t.string "name", null: false
    t.datetime "updated_at", null: false
    t.index ["geom"], name: "index_disputed_areas_on_geom", using: :gist
  end

  create_table "exploration_cell_coverages", force: :cascade do |t|
    t.jsonb "areas", default: {}, null: false
    t.string "cell_id", null: false
    t.bigint "dataset_id", null: false
    t.index ["dataset_id", "cell_id"], name: "index_exploration_cell_coverages_on_dataset_id_and_cell_id", unique: true
    t.index ["dataset_id"], name: "index_exploration_cell_coverages_on_dataset_id"
  end

  create_table "exploration_cells", id: :string, force: :cascade do |t|
    t.geometry "geom", limit: {srid: 4326, type: "multi_polygon"}, null: false
  end

  create_table "exploration_country_totals", force: :cascade do |t|
    t.float "opened_area", default: 0.0, null: false
    t.bigint "snapshot_id", null: false
    t.bigint "territory_id", null: false
    t.boolean "visited", default: false, null: false
    t.index ["snapshot_id", "territory_id"], name: "idx_on_snapshot_id_territory_id_2f200e71d8", unique: true
    t.index ["snapshot_id"], name: "index_exploration_country_totals_on_snapshot_id"
    t.index ["territory_id"], name: "index_exploration_country_totals_on_territory_id"
  end

  create_table "exploration_datasets", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "updated_at", null: false
    t.string "version", null: false
    t.float "world_land_area"
    t.index ["version"], name: "index_exploration_datasets_on_version", unique: true
  end

  create_table "exploration_openings", force: :cascade do |t|
    t.string "cell_id", null: false
    t.bigint "first_timestamp", null: false
    t.bigint "point_id", null: false
    t.bigint "snapshot_id", null: false
    t.index ["snapshot_id", "cell_id"], name: "index_exploration_openings_on_snapshot_id_and_cell_id", unique: true
    t.index ["snapshot_id", "first_timestamp"], name: "index_exploration_openings_on_snapshot_id_and_first_timestamp"
    t.index ["snapshot_id"], name: "index_exploration_openings_on_snapshot_id"
  end

  create_table "exploration_snapshots", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.bigint "dataset_id", null: false
    t.bigint "revision", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.float "world_opened_area"
    t.index ["dataset_id"], name: "index_exploration_snapshots_on_dataset_id"
    t.index ["user_id"], name: "index_exploration_snapshots_on_user_id"
  end

  create_table "exploration_states", force: :cascade do |t|
    t.datetime "activated_at"
    t.datetime "created_at", null: false
    t.datetime "failed_at"
    t.bigint "published_revision", default: 0, null: false
    t.datetime "requested_at"
    t.bigint "revision", default: 1, null: false
    t.bigint "snapshot_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["snapshot_id"], name: "index_exploration_states_on_snapshot_id"
    t.index ["user_id"], name: "index_exploration_states_on_user_id", unique: true
  end

  create_table "exploration_territories", force: :cascade do |t|
    t.geometry "boundary", limit: {srid: 4326, type: "multi_polygon"}, null: false
    t.string "code", null: false
    t.bigint "dataset_id", null: false
    t.string "kind", default: "country", null: false
    t.geometry "land", limit: {srid: 4326, type: "multi_polygon"}, null: false
    t.float "land_area", null: false
    t.string "name", null: false
    t.jsonb "source_metadata", default: {}, null: false
    t.string "timezone"
    t.index ["boundary"], name: "index_exploration_territories_on_boundary", using: :gist
    t.index ["dataset_id", "code"], name: "index_exploration_territories_on_dataset_id_and_code", unique: true
    t.index ["dataset_id", "kind"], name: "index_exploration_territories_on_dataset_id_and_kind"
    t.index ["dataset_id"], name: "index_exploration_territories_on_dataset_id"
    t.index ["land"], name: "index_exploration_territories_on_land", using: :gist
  end

  create_table "exports", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "end_at"
    t.text "error_message"
    t.integer "file_format", default: 0
    t.integer "file_type", default: 0, null: false
    t.bigint "import_id"
    t.boolean "import_scope_unavailable", default: false, null: false
    t.string "name", null: false
    t.datetime "processing_started_at"
    t.datetime "start_at"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.string "url"
    t.bigint "user_id", null: false
    t.index ["file_type"], name: "index_exports_on_file_type"
    t.index ["status"], name: "index_exports_on_status"
    t.index ["user_id"], name: "index_exports_on_user_id"
  end

  create_table "families", force: :cascade do |t|
    t.datetime "access_until"
    t.datetime "created_at", null: false
    t.bigint "creator_id", null: false
    t.string "name", limit: 50, null: false
    t.datetime "updated_at", null: false
    t.index ["creator_id"], name: "index_families_on_creator_id"
  end

  create_table "family_invitations", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email", null: false
    t.datetime "expires_at", null: false
    t.bigint "family_id", null: false
    t.bigint "invited_by_id", null: false
    t.integer "status", default: 0, null: false
    t.string "token", null: false
    t.datetime "updated_at", null: false
    t.index ["family_id", "email"], name: "index_family_invitations_on_family_id_and_email"
    t.index ["family_id", "status", "expires_at"], name: "index_family_invitations_on_family_status_expires"
    t.index ["status", "expires_at"], name: "index_family_invitations_on_status_and_expires_at"
    t.index ["status", "updated_at"], name: "index_family_invitations_on_status_and_updated_at"
    t.index ["token"], name: "index_family_invitations_on_token", unique: true
  end

  create_table "family_location_requests", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.bigint "family_id", null: false
    t.bigint "requester_id", null: false
    t.datetime "responded_at"
    t.integer "status", default: 0, null: false
    t.string "suggested_duration", default: "24h", null: false
    t.bigint "target_user_id", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at", "status"], name: "idx_family_loc_requests_expires_status"
    t.index ["family_id"], name: "index_family_location_requests_on_family_id"
    t.index ["requester_id", "target_user_id", "status"], name: "idx_family_loc_requests_requester_target_status"
    t.index ["target_user_id", "status"], name: "idx_family_loc_requests_target_status"
  end

  create_table "family_memberships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "family_id", null: false
    t.integer "role", default: 1, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["family_id", "role"], name: "index_family_memberships_on_family_and_role"
    t.index ["user_id"], name: "index_family_memberships_on_user_id", unique: true
  end

  create_table "flights", force: :cascade do |t|
    t.string "aircraft_name"
    t.string "aircraft_reg"
    t.string "airline_iata"
    t.string "airline_name"
    t.datetime "arrival_time"
    t.datetime "created_at", null: false
    t.string "date_precision", default: "day", null: false
    t.datetime "departure_time"
    t.float "distance_km"
    t.integer "external_id", null: false
    t.date "flight_date"
    t.string "flight_number"
    t.string "from_code"
    t.float "from_lat"
    t.float "from_lon"
    t.string "from_name"
    t.text "note"
    t.jsonb "raw", default: {}, null: false
    t.string "seat"
    t.string "seat_class"
    t.string "to_code"
    t.float "to_lat"
    t.float "to_lon"
    t.string "to_name"
    t.jsonb "track_coordinates"
    t.datetime "track_updated_at"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "departure_time"], name: "index_flights_on_user_id_and_departure_time"
    t.index ["user_id", "external_id"], name: "index_flights_on_user_id_and_external_id", unique: true
    t.index ["user_id"], name: "index_flights_on_user_id"
  end

  create_table "flipper_features", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_flipper_features_on_key", unique: true
  end

  create_table "flipper_gates", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "feature_key", null: false
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.text "value"
    t.index ["feature_key", "key", "value"], name: "index_flipper_gates_on_feature_key_and_key_and_value", unique: true
  end

  create_table "geofence_events", force: :cascade do |t|
    t.integer "accuracy_m"
    t.datetime "created_at", null: false
    t.string "device_id"
    t.integer "event_type", null: false
    t.geography "lonlat", limit: {srid: 4326, type: "st_point", geographic: true}, null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "occurred_at", null: false
    t.bigint "place_id"
    t.string "place_name"
    t.datetime "received_at", null: false
    t.integer "source", null: false
    t.boolean "synthetic", default: false, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.integer "webhook_skip_reason"
    t.index ["created_at"], name: "index_geofence_events_synthetic_on_created_at", where: "synthetic"
    t.index ["place_id", "occurred_at"], name: "index_geofence_events_on_place_id_and_occurred_at", order: { occurred_at: :desc }
    t.index ["user_id", "occurred_at"], name: "index_geofence_events_on_user_id_and_occurred_at", order: { occurred_at: :desc }
  end

  create_table "homes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "place_id", null: false
    t.date "started_on"
    t.date "ended_on"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["place_id"], name: "index_homes_on_place_id"
    t.index ["user_id"], name: "index_homes_on_user_id"
    t.check_constraint "ended_on IS NULL OR started_on IS NULL OR ended_on >= started_on", name: "homes_end_not_before_start"
  end

  create_table "imports", force: :cascade do |t|
    t.jsonb "additional_data_extraction", default: {}, null: false
    t.integer "additional_data_extraction_status", default: 0, null: false
    t.datetime "created_at", null: false
    t.boolean "demo", default: false, null: false
    t.integer "doubles", default: 0
    t.text "error_message"
    t.string "name", null: false
    t.integer "points_count", default: 0
    t.integer "processed", default: 0
    t.datetime "processing_started_at"
    t.jsonb "raw_data"
    t.integer "raw_points", default: 0
    t.integer "source"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "archive_import_id"
    t.index ["additional_data_extraction_status"], name: "index_imports_on_additional_data_extraction_status"
    t.index ["archive_import_id"], name: "index_imports_on_archive_import_id", where: "(archive_import_id IS NOT NULL)"
    t.index ["source"], name: "index_imports_on_source"
    t.index ["status"], name: "index_imports_on_status"
    t.index ["user_id"], name: "index_imports_on_user_id"
  end

  create_table "instance_settings", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "encrypted_value"
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.jsonb "value"
    t.index ["key"], name: "index_instance_settings_on_key", unique: true
  end

  create_table "legacy_area_place_mappings", force: :cascade do |t|
    t.bigint "area_id", null: false
    t.datetime "created_at", null: false
    t.bigint "place_id", null: false
    t.datetime "updated_at", null: false
    t.index ["area_id"], name: "index_legacy_area_place_mappings_on_area_id", unique: true
    t.index ["place_id"], name: "index_legacy_area_place_mappings_on_place_id"
  end

  create_table "notes", force: :cascade do |t|
    t.bigint "attachable_id"
    t.string "attachable_type"
    t.text "body"
    t.datetime "created_at", null: false
    t.geography "lonlat", limit: {srid: 4326, type: "st_point", geographic: true}
    t.datetime "noted_at"
    t.string "source_digest"
    t.string "title"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index "attachable_type, attachable_id, ((noted_at)::date)", name: "index_notes_on_attachable_and_noted_date", unique: true, where: "(attachable_id IS NOT NULL)"
    t.index ["attachable_type", "attachable_id"], name: "index_notes_on_attachable_type_and_attachable_id"
    t.index ["lonlat"], name: "index_notes_on_lonlat", using: :gist
    t.index ["user_id", "noted_at"], name: "index_notes_on_user_id_and_noted_at"
    t.index ["user_id"], name: "index_notes_on_user_id"
  end

  create_table "notifications", force: :cascade do |t|
    t.string "action_path"
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.integer "kind", default: 0, null: false
    t.datetime "read_at"
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["kind"], name: "index_notifications_on_kind"
    t.index ["user_id"], name: "index_notifications_on_user_id"
  end

  create_table "pending_imports", force: :cascade do |t|
    t.uuid "claim_ticket", default: -> { "gen_random_uuid()" }, null: false
    t.datetime "claimed_at"
    t.bigint "claimed_by_user_id"
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "origin", null: false
    t.string "original_filename", null: false
    t.string "source_hint"
    t.datetime "updated_at", null: false
    t.index ["claim_ticket"], name: "index_pending_imports_on_claim_ticket", unique: true
    t.index ["claimed_by_user_id"], name: "index_pending_imports_on_claimed_by_user_id"
    t.index ["expires_at"], name: "index_pending_imports_on_expires_at"
  end

  create_table "place_duplicate_dismissals", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "group_key", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "group_key"], name: "index_place_duplicate_dismissals_on_user_id_and_group_key", unique: true
  end

  create_table "place_visits", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "place_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "visit_id", null: false
    t.index ["place_id"], name: "index_place_visits_on_place_id"
    t.index ["visit_id", "place_id"], name: "idx_place_visits_visit_id_place_id", unique: true
  end

  create_table "places", force: :cascade do |t|
    t.datetime "archived_at"
    t.string "city"
    t.string "country"
    t.datetime "created_at", null: false
    t.boolean "demo", default: false, null: false
    t.jsonb "geodata", default: {}, null: false
    t.boolean "geofence", default: false, null: false
    t.bigint "import_id"
    t.decimal "latitude", precision: 10, scale: 6, null: false
    t.decimal "longitude", precision: 10, scale: 6, null: false
    t.geography "lonlat", limit: {srid: 4326, type: "st_point", geographic: true}
    t.string "name", null: false
    t.datetime "name_locked_at"
    t.text "note"
    t.datetime "reverse_geocoded_at"
    t.integer "source", default: 0
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.integer "visit_radius", default: 50, null: false
    t.date "started_on"
    t.date "ended_on"
    t.index "(((geodata -> 'properties'::text) ->> 'osm_id'::text))", name: "index_places_on_geodata_osm_id"
    t.index "user_id, ((geodata ->> 'external_place_id'::text))", name: "idx_places_user_external_place_id", unique: true, where: "((geodata ->> 'external_place_id'::text) IS NOT NULL)"
    t.index ["demo"], name: "index_places_on_demo_true", where: "(demo = true)"
    t.index ["import_id"], name: "idx_places_import_id_extracted", where: "(import_id IS NOT NULL)"
    t.index ["lonlat"], name: "index_places_on_lonlat", using: :gist
    t.index ["user_id"], name: "index_places_on_user_id"
    t.index ["user_id"], name: "index_places_on_user_id_geofence", where: "geofence"
    t.check_constraint "visit_radius > 0", name: "places_visit_radius_positive"
  end

  create_table "planned_accommodations", force: :cascade do |t|
    t.string "address"
    t.string "check_in_at"
    t.string "check_out_at"
    t.datetime "created_at", null: false
    t.date "ends_on"
    t.decimal "latitude", precision: 10, scale: 6
    t.decimal "longitude", precision: 10, scale: 6
    t.string "name", null: false
    t.text "notes"
    t.date "starts_on"
    t.bigint "trip_id", null: false
    t.datetime "updated_at", null: false
    t.index ["trip_id"], name: "index_planned_accommodations_on_trip_id"
  end

  create_table "planned_day_notes", force: :cascade do |t|
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.string "noted_at"
    t.bigint "planned_day_id", null: false
    t.integer "position", null: false
    t.datetime "updated_at", null: false
    t.index ["planned_day_id", "position"], name: "index_planned_day_notes_on_planned_day_id_and_position", unique: true
    t.index ["planned_day_id"], name: "index_planned_day_notes_on_planned_day_id"
  end

  create_table "planned_days", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.date "date", null: false
    t.text "notes"
    t.integer "position", null: false
    t.string "title"
    t.bigint "trip_id", null: false
    t.datetime "updated_at", null: false
    t.index ["trip_id", "date"], name: "index_planned_days_on_trip_id_and_date", unique: true
    t.index ["trip_id"], name: "index_planned_days_on_trip_id"
  end

  create_table "planned_reservations", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "ends_at"
    t.string "location"
    t.text "notes"
    t.bigint "planned_day_id"
    t.string "reservation_type"
    t.datetime "starts_at"
    t.string "status"
    t.string "title", null: false
    t.bigint "trip_id", null: false
    t.datetime "updated_at", null: false
    t.index ["planned_day_id"], name: "index_planned_reservations_on_planned_day_id"
    t.index ["trip_id"], name: "index_planned_reservations_on_trip_id"
  end

  create_table "planned_stops", force: :cascade do |t|
    t.string "address"
    t.string "category"
    t.datetime "created_at", null: false
    t.integer "duration_minutes"
    t.string "ends_at"
    t.decimal "latitude", precision: 10, scale: 6
    t.decimal "longitude", precision: 10, scale: 6
    t.string "name", null: false
    t.text "notes"
    t.bigint "planned_day_id", null: false
    t.integer "position", null: false
    t.string "starts_at"
    t.string "transport_mode"
    t.datetime "updated_at", null: false
    t.index ["planned_day_id", "position"], name: "index_planned_stops_on_planned_day_id_and_position", unique: true
    t.index ["planned_day_id"], name: "index_planned_stops_on_planned_day_id"
  end

  create_table "planned_travellers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.boolean "owner", default: false, null: false
    t.bigint "trip_id", null: false
    t.datetime "updated_at", null: false
    t.index ["trip_id"], name: "index_planned_travellers_on_trip_id"
  end

  create_table "planned_unplanned_places", force: :cascade do |t|
    t.string "address"
    t.string "category"
    t.datetime "created_at", null: false
    t.integer "duration_minutes"
    t.string "ends_at"
    t.decimal "latitude", precision: 10, scale: 6
    t.decimal "longitude", precision: 10, scale: 6
    t.string "name", null: false
    t.text "notes"
    t.integer "position", null: false
    t.string "starts_at"
    t.string "transport_mode"
    t.bigint "trip_id", null: false
    t.datetime "updated_at", null: false
    t.index ["trip_id", "position"], name: "index_planned_unplanned_places_on_trip_id_and_position", unique: true
    t.index ["trip_id"], name: "index_planned_unplanned_places_on_trip_id"
  end

  create_table "point_revisions", force: :cascade do |t|
    t.date "month", null: false
    t.uuid "revision", default: -> { "gen_random_uuid()" }, null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "month"], name: "index_point_revisions_on_user_id_and_month", unique: true
  end

  create_table "point_sources", id: :serial, force: :cascade do |t|
    t.integer "battery_status"
    t.string "bssid"
    t.integer "connection"
    t.datetime "created_at", null: false
    t.string "digest", limit: 32, null: false
    t.text "in_regions", array: true
    t.text "inrids", array: true
    t.string "ssid"
    t.string "topic"
    t.string "tracker_id"
    t.integer "trigger"
    t.datetime "updated_at", null: false
    t.index ["digest"], name: "index_point_sources_on_digest", unique: true
  end

  create_table "points", force: :cascade do |t|
    t.integer "accuracy"
    t.integer "altitude"
    t.decimal "altitude_decimal", precision: 10, scale: 2
    t.boolean "anomaly"
    t.boolean "anomaly_override", default: false, null: false
    t.integer "battery"
    t.integer "battery_status"
    t.string "bssid"
    t.string "city"
    t.integer "connection"
    t.string "country"
    t.bigint "country_id"
    t.string "country_name"
    t.decimal "course", precision: 8, scale: 5
    t.decimal "course_accuracy", precision: 8, scale: 5
    t.datetime "created_at", null: false
    t.string "external_track_id"
    t.jsonb "geodata", default: {}, null: false
    t.bigint "import_id"
    t.text "in_regions", default: [], array: true
    t.text "inrids", default: [], array: true
    t.integer "lock_version", default: 0, null: false
    t.geography "lonlat", limit: {srid: 4326, type: "st_point", geographic: true}
    t.integer "mode"
    t.jsonb "motion_data", default: {}, null: false
    t.string "ping"
    t.jsonb "raw_data", default: {}
    t.bigint "raw_data_archive_id"
    t.boolean "raw_data_archived", default: false, null: false
    t.datetime "reverse_geocoded_at"
    t.integer "source_id"
    t.string "ssid"
    t.integer "timestamp"
    t.string "topic"
    t.bigint "track_id"
    t.string "tracker_id"
    t.integer "trigger"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.string "velocity"
    t.integer "vertical_accuracy"
    t.bigint "visit_id"
    t.index ["id"], name: "index_points_on_not_reverse_geocoded", where: "(reverse_geocoded_at IS NULL)"
    t.index ["import_id"], name: "index_points_on_import_id"
    t.index ["lonlat"], name: "index_points_on_lonlat", using: :gist
    t.index ["raw_data_archive_id"], name: "index_points_on_raw_data_archive_id"
    t.index ["track_id", "timestamp"], name: "idx_points_track_id_timestamp"
    t.index ["user_id", "created_at"], name: "index_points_on_user_id_and_created_at"
    t.index ["user_id", "id"], name: "index_points_on_unarchived", where: "((raw_data_archived = false) AND (raw_data <> '{}'::jsonb))"
    t.index ["user_id", "timestamp", "lonlat"], name: "index_points_on_user_id_timestamp_lonlat", unique: true
    t.index ["user_id"], name: "idx_points_user_id_legacy_tracker", where: "((tracker_id)::text = ANY (ARRAY[('google-maps-timeline-export'::character varying)::text, ('google-maps-phone-timeline-export'::character varying)::text]))"
    t.index ["user_id"], name: "index_points_on_user_id_geocoded_without_data", where: "((reverse_geocoded_at IS NOT NULL) AND (city IS NULL) AND (country_name IS NULL) AND (country IS NULL) AND (country_id IS NULL))"
    t.index ["visit_id"], name: "index_points_on_visit_id"
  end

  create_table "points_raw_data_archives", force: :cascade do |t|
    t.datetime "archived_at", null: false
    t.integer "chunk_number", default: 1, null: false
    t.datetime "created_at", null: false
    t.jsonb "metadata", default: {}, null: false
    t.integer "month", null: false
    t.integer "point_count", null: false
    t.string "point_ids_checksum", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.datetime "verified_at"
    t.integer "year", null: false
    t.index ["archived_at"], name: "index_points_raw_data_archives_on_archived_at"
    t.index ["user_id", "year", "month", "chunk_number"], name: "index_raw_data_archives_uniqueness", unique: true
    t.index ["user_id", "year", "month"], name: "index_points_raw_data_archives_on_user_id_and_year_and_month"
    t.index ["user_id"], name: "index_points_raw_data_archives_on_user_id"
  end

  create_table "posters", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.jsonb "settings", default: {}, null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_posters_on_user_id"
  end

  create_table "regions", force: :cascade do |t|
    t.string "code", null: false
    t.datetime "created_at", null: false
    t.geometry "geom", limit: {srid: 4326, type: "multi_polygon"}, null: false
    t.datetime "updated_at", null: false
    t.index ["code"], name: "index_regions_on_code", unique: true
    t.index ["geom"], name: "index_regions_on_geom", using: :gist
  end

  create_table "route_videos", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expired_at"
    t.string "name", null: false
    t.jsonb "settings", default: {}, null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "created_at"], name: "index_route_videos_on_user_id_and_created_at"
  end

  create_table "service_settings", force: :cascade do |t|
    t.boolean "active", default: false, null: false
    t.jsonb "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.text "credentials"
    t.string "provider", null: false
    t.integer "service", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "service", "provider"], name: "index_service_settings_on_user_id_and_service_and_provider", unique: true
    t.index ["user_id", "service"], name: "index_service_settings_on_user_service_active", unique: true, where: "active"
    t.index ["user_id"], name: "index_service_settings_on_user_id"
  end

  create_table "shared_links", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at"
    t.datetime "last_accessed_at"
    t.string "magic_phrase", limit: 255
    t.string "name", limit: 255, null: false
    t.bigint "resource_id"
    t.integer "resource_type", null: false
    t.datetime "revoked_at"
    t.jsonb "settings", default: {}, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.integer "view_count", default: 0, null: false
    t.index ["resource_type", "resource_id"], name: "index_shared_links_on_resource_type_and_resource_id", where: "(resource_id IS NOT NULL)"
    t.index ["user_id"], name: "index_shared_links_active_by_user", where: "(revoked_at IS NULL)"
    t.index ["user_id"], name: "index_shared_links_on_user_id"
  end

  create_table "stats", force: :cascade do |t|
    t.integer "calculation_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.jsonb "daily_distance", default: {}
    t.bigint "distance", null: false
    t.bigint "flight_distance", default: 0, null: false
    t.jsonb "h3_hex_ids", default: {}
    t.integer "month", null: false
    t.datetime "repair_deferred_at"
    t.jsonb "sharing_settings", default: {}
    t.uuid "sharing_uuid"
    t.jsonb "toponyms"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.integer "year", null: false
    t.index ["distance"], name: "index_stats_on_distance"
    t.index ["h3_hex_ids"], name: "index_stats_on_h3_hex_ids", where: "((h3_hex_ids IS NOT NULL) AND (h3_hex_ids <> '{}'::jsonb))", using: :gin
    t.index ["month"], name: "index_stats_on_month"
    t.index ["sharing_uuid"], name: "index_stats_on_sharing_uuid", unique: true
    t.index ["user_id", "year", "month"], name: "index_stats_on_user_id_year_month", unique: true
    t.index ["user_id"], name: "index_stats_on_user_id"
    t.index ["year"], name: "index_stats_on_year"
  end

  create_table "taggings", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "tag_id", null: false
    t.bigint "taggable_id", null: false
    t.string "taggable_type", null: false
    t.datetime "updated_at", null: false
    t.index ["tag_id"], name: "index_taggings_on_tag_id"
    t.index ["taggable_type", "taggable_id", "tag_id"], name: "index_taggings_on_taggable_and_tag", unique: true
    t.index ["taggable_type", "taggable_id"], name: "index_taggings_on_taggable"
  end

  create_table "tags", force: :cascade do |t|
    t.string "color"
    t.datetime "created_at", null: false
    t.boolean "demo", default: false, null: false
    t.string "icon"
    t.string "name", null: false
    t.integer "privacy_radius_meters"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["demo"], name: "index_tags_on_demo_true", where: "(demo = true)"
    t.index ["privacy_radius_meters"], name: "index_tags_on_privacy_radius_meters", where: "(privacy_radius_meters IS NOT NULL)"
    t.index ["user_id", "name"], name: "index_tags_on_user_id_and_name", unique: true
    t.index ["user_id"], name: "index_tags_on_user_id"
  end

  create_table "timezones", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.geometry "geom", limit: {srid: 4326, type: "geometry"}, null: false
    t.string "tzid", null: false
    t.datetime "updated_at", null: false
    t.index ["geom"], name: "index_timezones_on_geom", using: :gist
  end

  create_table "track_revisions", force: :cascade do |t|
    t.date "month", null: false
    t.uuid "revision", default: -> { "gen_random_uuid()" }, null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "month"], name: "index_track_revisions_on_user_id_and_month", unique: true
  end

  create_table "track_segments", force: :cascade do |t|
    t.float "avg_acceleration"
    t.float "avg_speed"
    t.integer "confidence", default: 0
    t.float "confidence_score"
    t.datetime "corrected_at"
    t.datetime "created_at", null: false
    t.integer "distance"
    t.integer "duration"
    t.timestamptz "end_at"
    t.integer "end_index"
    t.float "max_speed"
    t.geometry "path", limit: {srid: 4326, type: "line_string"}
    t.string "source"
    t.timestamptz "start_at"
    t.integer "start_index"
    t.bigint "track_id", null: false
    t.integer "transportation_mode", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["corrected_at"], name: "index_track_segments_on_corrected_at", where: "(corrected_at IS NOT NULL)"
    t.index ["track_id", "start_at"], name: "idx_track_segments_track_start_at_unique", unique: true, where: "(start_at IS NOT NULL)"
    t.index ["track_id", "start_index", "end_index"], name: "index_track_segments_on_track_and_indices"
    t.index ["track_id", "start_index"], name: "idx_track_segments_track_start_index_unique", unique: true
    t.index ["track_id", "transportation_mode"], name: "index_track_segments_on_track_id_and_transportation_mode"
  end

  create_table "tracks", force: :cascade do |t|
    t.float "avg_speed"
    t.datetime "created_at", null: false
    t.boolean "demo", default: false, null: false
    t.bigint "distance"
    t.integer "dominant_mode", default: 0
    t.integer "duration"
    t.integer "elevation_gain"
    t.integer "elevation_loss"
    t.integer "elevation_max"
    t.integer "elevation_min"
    t.datetime "end_at", null: false
    t.bigint "import_id"
    t.integer "lock_version", default: 0, null: false
    t.datetime "map_matched_at"
    t.jsonb "map_matching_data", default: {}, null: false
    t.string "map_matching_input_digest"
    t.integer "map_matching_status"
    t.geometry "matched_path", limit: {srid: 4326, type: "multi_line_string"}
    t.geometry "original_path", limit: {srid: 4326, type: "line_string"}, null: false
    t.datetime "start_at", null: false
    t.string "tracker_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index "user_id, COALESCE(tracker_id, ''::character varying), start_at, end_at", name: "index_tracks_on_user_tracker_start_end_unique", unique: true
    t.index ["demo"], name: "index_tracks_on_demo_true", where: "(demo = true)"
    t.index ["dominant_mode"], name: "index_tracks_on_dominant_mode"
    t.index ["import_id"], name: "idx_tracks_import_id_extracted", where: "(import_id IS NOT NULL)"
    t.index ["matched_path"], name: "index_tracks_on_matched_path", where: "(matched_path IS NOT NULL)", using: :gist
    t.index ["original_path"], name: "index_tracks_on_original_path", using: :gist
    t.index ["user_id", "start_at"], name: "idx_tracks_user_id_start_at"
    t.index ["user_id", "tracker_id", "end_at"], name: "idx_tracks_user_tracker_end_at"
    t.index ["user_id"], name: "index_tracks_on_user_id"
  end

  create_table "trip_detection_dismissals", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.datetime "started_at", null: false
    t.datetime "ended_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_trip_detection_dismissals_on_user_id"
  end

  create_table "trip_sources", force: :cascade do |t|
    t.text "api_key"
    t.string "base_url", null: false
    t.datetime "created_at", null: false
    t.boolean "importing", default: false, null: false
    t.text "last_error"
    t.datetime "last_synced_at"
    t.string "provider", null: false
    t.string "selection_token"
    t.boolean "skip_ssl_verification", default: false, null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "provider", "base_url"], name: "index_trip_sources_on_user_id_and_provider_and_base_url", unique: true
    t.index ["user_id"], name: "index_trip_sources_on_user_id"
  end

  create_table "trips", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "demo", default: false, null: false
    t.bigint "distance"
    t.datetime "ended_at", null: false
    t.datetime "last_recalculated_at"
    t.string "name", null: false
    t.geometry "path", limit: {srid: 4326, type: "line_string"}
    t.string "source_digest"
    t.string "source_identifier"
    t.jsonb "source_snapshot", default: {}, null: false
    t.integer "source_status"
    t.datetime "source_synced_at"
    t.datetime "started_at", null: false
    t.bigint "trip_source_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.jsonb "visited_countries", default: {}, null: false
    t.integer "origin", default: 0, null: false
    t.datetime "user_edited_at"
    t.index ["demo"], name: "index_trips_on_demo_true", where: "(demo = true)"
    t.index ["trip_source_id", "source_identifier"], name: "index_trips_on_source_identifier", unique: true, where: "((trip_source_id IS NOT NULL) AND (source_identifier IS NOT NULL))"
    t.index ["trip_source_id"], name: "index_trips_on_trip_source_id"
    t.index ["user_id", "started_at", "ended_at"], name: "index_trips_on_detected_period", unique: true, where: "((origin = 1) AND (user_edited_at IS NULL))"
    t.index ["user_id"], name: "index_trips_on_user_id"
  end

  create_table "user_achievements", force: :cascade do |t|
    t.string "achievement_key", null: false
    t.datetime "created_at", null: false
    t.datetime "earned_at", null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "achievement_key"], name: "index_user_achievements_on_user_id_and_achievement_key", unique: true
  end

  create_table "users", force: :cascade do |t|
    t.datetime "active_until"
    t.boolean "admin", default: false
    t.string "api_key", default: "", null: false
    t.integer "changelog_consent"
    t.integer "consumed_timestep"
    t.datetime "created_at", null: false
    t.datetime "current_sign_in_at"
    t.string "current_sign_in_ip"
    t.datetime "deleted_at"
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.integer "failed_attempts", default: 0, null: false
    t.integer "failed_otp_attempts", default: 0, null: false
    t.string "first_name"
    t.string "last_name"
    t.datetime "last_sign_in_at"
    t.string "last_sign_in_ip"
    t.datetime "locked_at"
    t.text "otp_backup_codes", array: true
    t.datetime "otp_locked_at"
    t.boolean "otp_required_for_login", default: false, null: false
    t.string "otp_secret"
    t.integer "plan", default: 1, null: false
    t.integer "points_count", default: 0, null: false
    t.string "provider"
    t.datetime "remember_created_at"
    t.datetime "reset_password_sent_at"
    t.string "reset_password_token"
    t.jsonb "settings", default: {"fog_of_war_meters" => "100", "meters_between_routes" => "1000", "minutes_between_routes" => "60"}
    t.integer "sign_in_count", default: 0, null: false
    t.string "signup_variant"
    t.datetime "stats_swept_at"
    t.integer "status", default: 0
    t.integer "subscription_source", default: 0, null: false
    t.string "theme", default: "dark", null: false
    t.string "uid"
    t.string "unlock_token"
    t.datetime "updated_at", null: false
    t.string "utm_campaign"
    t.string "utm_content"
    t.string "utm_medium"
    t.string "utm_source"
    t.string "utm_term"
    t.datetime "visits_redetected_at", default: -> { "CURRENT_TIMESTAMP" }
    t.boolean "product_analytics_consent"
    t.datetime "product_analytics_consented_at"
    t.datetime "product_analytics_revoked_at"
    t.index ["api_key"], name: "index_users_on_api_key"
    t.index ["deleted_at"], name: "index_users_on_deleted_at"
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["otp_locked_at"], name: "index_users_on_otp_locked_at_not_null", where: "(otp_locked_at IS NOT NULL)"
    t.index ["plan"], name: "index_users_on_plan"
    t.index ["provider", "uid"], name: "index_users_on_provider_and_uid_present", unique: true, where: "((provider IS NOT NULL) AND (uid IS NOT NULL))"
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.index ["signup_variant"], name: "index_users_on_signup_variant_reverse_trial", where: "((signup_variant)::text = 'reverse_trial'::text)"
    t.index ["status"], name: "index_users_on_status"
    t.index ["unlock_token"], name: "index_users_on_unlock_token", unique: true
    t.index ["visits_redetected_at"], name: "index_users_on_visits_redetected_at"
  end

  add_check_constraint "users", "admin IS NOT NULL", name: "users_admin_null", validate: false

  create_table "visits", force: :cascade do |t|
    t.bigint "area_id"
    t.integer "confidence", limit: 2
    t.jsonb "confidence_breakdown", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.boolean "demo", default: false, null: false
    t.integer "detection_version", limit: 2
    t.integer "duration", null: false
    t.datetime "ended_at", null: false
    t.bigint "import_id"
    t.string "location_label"
    t.string "name"
    t.bigint "place_id"
    t.datetime "started_at", null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["area_id"], name: "index_visits_on_area_id"
    t.index ["demo"], name: "index_visits_on_demo_true", where: "(demo = true)"
    t.index ["import_id"], name: "idx_visits_import_id_extracted", where: "(import_id IS NOT NULL)"
    t.index ["place_id"], name: "index_visits_on_place_id"
    t.index ["started_at"], name: "index_visits_on_started_at"
    t.index ["user_id", "started_at", "place_id"], name: "idx_visits_user_started_at_place_unique", unique: true
    t.index ["user_id"], name: "index_visits_on_user_id"
  end

  create_table "webhook_deliveries", force: :cascade do |t|
    t.integer "attempt_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "delivered_at"
    t.string "error_message"
    t.bigint "geofence_event_id", null: false
    t.text "response_body"
    t.integer "response_status"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "webhook_id", null: false
    t.index ["created_at"], name: "index_webhook_deliveries_on_created_at"
    t.index ["geofence_event_id"], name: "index_webhook_deliveries_on_geofence_event_id"
    t.index ["webhook_id", "created_at"], name: "index_webhook_deliveries_on_webhook_id_and_created_at", order: { created_at: :desc }
  end

  create_table "webhooks", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.integer "consecutive_failures", default: 0, null: false
    t.datetime "created_at", null: false
    t.integer "event_types", default: [0, 1], null: false, array: true
    t.datetime "last_delivery_at"
    t.datetime "last_success_at"
    t.string "name", null: false
    t.bigint "place_ids", default: [], null: false, array: true
    t.string "secret", null: false
    t.datetime "updated_at", null: false
    t.string "url", null: false
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_webhooks_on_user_id"
  end

  add_foreign_key "achievement_city_selections", "users", on_delete: :cascade
  add_foreign_key "achievement_collectible_events", "achievement_collectibles", column: "collectible_id", on_delete: :cascade
  add_foreign_key "achievement_collectibles", "achievement_city_selections", column: "city_selection_id", on_delete: :nullify
  add_foreign_key "achievement_collectibles", "achievement_selections", column: "selection_id", on_delete: :nullify
  add_foreign_key "achievement_collectibles", "users", on_delete: :cascade
  add_foreign_key "achievement_collection_states", "users", on_delete: :cascade
  add_foreign_key "achievement_progresses", "users"
  add_foreign_key "achievement_selections", "places", on_delete: :cascade
  add_foreign_key "achievement_selections", "users", on_delete: :cascade
  add_foreign_key "achievement_unlock_events", "users", on_delete: :cascade
  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "analytics_events", "users", on_delete: :cascade
  add_foreign_key "areas", "users"
  add_foreign_key "digests", "users"
  add_foreign_key "exploration_cell_coverages", "exploration_cells", column: "cell_id"
  add_foreign_key "exploration_cell_coverages", "exploration_datasets", column: "dataset_id", on_delete: :cascade
  add_foreign_key "exploration_country_totals", "exploration_snapshots", column: "snapshot_id", on_delete: :cascade
  add_foreign_key "exploration_country_totals", "exploration_territories", column: "territory_id"
  add_foreign_key "exploration_openings", "exploration_snapshots", column: "snapshot_id", on_delete: :cascade
  add_foreign_key "exploration_snapshots", "exploration_datasets", column: "dataset_id"
  add_foreign_key "exploration_snapshots", "users", on_delete: :cascade
  add_foreign_key "exploration_states", "exploration_snapshots", column: "snapshot_id", on_delete: :nullify
  add_foreign_key "exploration_states", "users", on_delete: :cascade
  add_foreign_key "exploration_territories", "exploration_datasets", column: "dataset_id", on_delete: :cascade
  add_foreign_key "families", "users", column: "creator_id"
  add_foreign_key "family_invitations", "families"
  add_foreign_key "family_invitations", "users", column: "invited_by_id"
  add_foreign_key "family_location_requests", "families"
  add_foreign_key "family_location_requests", "users", column: "requester_id"
  add_foreign_key "family_location_requests", "users", column: "target_user_id"
  add_foreign_key "family_memberships", "families"
  add_foreign_key "family_memberships", "users"
  add_foreign_key "flights", "users"
  add_foreign_key "geofence_events", "places", on_delete: :nullify
  add_foreign_key "geofence_events", "users", on_delete: :cascade
  add_foreign_key "homes", "places", on_delete: :cascade
  add_foreign_key "homes", "users"
  add_foreign_key "legacy_area_place_mappings", "areas", on_delete: :cascade
  add_foreign_key "legacy_area_place_mappings", "places", on_delete: :cascade
  add_foreign_key "notes", "users"
  add_foreign_key "notifications", "users"
  add_foreign_key "pending_imports", "users", column: "claimed_by_user_id", on_delete: :nullify
  add_foreign_key "place_duplicate_dismissals", "users", on_delete: :cascade
  add_foreign_key "place_visits", "places"
  add_foreign_key "place_visits", "visits"
  add_foreign_key "planned_accommodations", "trips"
  add_foreign_key "planned_day_notes", "planned_days"
  add_foreign_key "planned_days", "trips"
  add_foreign_key "planned_reservations", "planned_days"
  add_foreign_key "planned_reservations", "trips"
  add_foreign_key "planned_stops", "planned_days"
  add_foreign_key "planned_travellers", "trips"
  add_foreign_key "planned_unplanned_places", "trips"
  add_foreign_key "points", "points_raw_data_archives", column: "raw_data_archive_id", on_delete: :restrict
  add_foreign_key "points", "tracks"
  add_foreign_key "points", "users"
  add_foreign_key "points", "visits"
  add_foreign_key "points_raw_data_archives", "users"
  add_foreign_key "posters", "users"
  add_foreign_key "route_videos", "users"
  add_foreign_key "service_settings", "users"
  add_foreign_key "shared_links", "users", on_delete: :cascade
  add_foreign_key "stats", "users"
  add_foreign_key "taggings", "tags"
  add_foreign_key "tags", "users"
  add_foreign_key "track_segments", "tracks"
  add_foreign_key "tracks", "users"
  add_foreign_key "trip_detection_dismissals", "users", on_delete: :cascade
  add_foreign_key "trip_sources", "users"
  add_foreign_key "trips", "trip_sources"
  add_foreign_key "trips", "users"
  add_foreign_key "user_achievements", "users"
  add_foreign_key "visits", "areas"
  add_foreign_key "visits", "places"
  add_foreign_key "visits", "users"
  add_foreign_key "webhook_deliveries", "geofence_events", on_delete: :cascade
  add_foreign_key "webhook_deliveries", "webhooks", on_delete: :cascade
  add_foreign_key "webhooks", "users", on_delete: :cascade
  execute File.read(Rails.root.join("db/achievement_collections_invalidation.sql"))
  execute File.read(Rails.root.join("db/exploration_invalidation.sql"))
  execute <<~SQL
    CREATE OR REPLACE FUNCTION public.points_revision_delete()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF current_setting('dawarich.defer_revisions', true) = 'on' THEN RETURN NULL; END IF;
      INSERT INTO point_revisions (user_id, month, revision)
      SELECT user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date, gen_random_uuid()
      FROM (SELECT user_id, timestamp FROM old_points) AS changed
      WHERE user_id IS NOT NULL AND timestamp IS NOT NULL
      GROUP BY user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date
      ORDER BY user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date
      ON CONFLICT (user_id, month) DO UPDATE SET revision = EXCLUDED.revision;
      RETURN NULL;
    END;
    $function$

  SQL
  execute <<~SQL
    CREATE OR REPLACE FUNCTION public.points_revision_insert()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF current_setting('dawarich.defer_revisions', true) = 'on' THEN RETURN NULL; END IF;
      INSERT INTO point_revisions (user_id, month, revision)
      SELECT user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date, gen_random_uuid()
      FROM (SELECT user_id, timestamp FROM new_points) AS changed
      WHERE user_id IS NOT NULL AND timestamp IS NOT NULL
      GROUP BY user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date
      ORDER BY user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date
      ON CONFLICT (user_id, month) DO UPDATE SET revision = EXCLUDED.revision;
      RETURN NULL;
    END;
    $function$

  SQL
  execute <<~SQL
    CREATE OR REPLACE FUNCTION public.points_revision_truncate()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF current_setting('dawarich.defer_revisions', true) = 'on' THEN RETURN NULL; END IF;
      INSERT INTO point_revisions (user_id, month, revision)
      SELECT user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date, gen_random_uuid()
      FROM (SELECT user_id, timestamp FROM points) AS changed
      WHERE user_id IS NOT NULL AND timestamp IS NOT NULL
      GROUP BY user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date
      ORDER BY user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date
      ON CONFLICT (user_id, month) DO UPDATE SET revision = EXCLUDED.revision;
      RETURN NULL;
    END;
    $function$

  SQL
  execute <<~SQL
    CREATE OR REPLACE FUNCTION public.points_revision_update()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF current_setting('dawarich.defer_revisions', true) = 'on' THEN RETURN NULL; END IF;
      INSERT INTO point_revisions (user_id, month, revision)
      SELECT user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date, gen_random_uuid()
      FROM (SELECT user_id, timestamp FROM old_points UNION ALL SELECT user_id, timestamp FROM new_points) AS changed
      WHERE user_id IS NOT NULL AND timestamp IS NOT NULL
      GROUP BY user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date
      ORDER BY user_id, date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date
      ON CONFLICT (user_id, month) DO UPDATE SET revision = EXCLUDED.revision;
      RETURN NULL;
    END;
    $function$

  SQL
  execute <<~SQL
    CREATE TRIGGER points_revision_delete AFTER DELETE ON public.points REFERENCING OLD TABLE AS old_points FOR EACH STATEMENT EXECUTE FUNCTION points_revision_delete()
  SQL
  execute <<~SQL
    CREATE TRIGGER points_revision_insert AFTER INSERT ON public.points REFERENCING NEW TABLE AS new_points FOR EACH STATEMENT EXECUTE FUNCTION points_revision_insert()
  SQL
  execute <<~SQL
    CREATE TRIGGER points_revision_truncate BEFORE TRUNCATE ON public.points FOR EACH STATEMENT EXECUTE FUNCTION points_revision_truncate()
  SQL
  execute <<~SQL
    CREATE TRIGGER points_revision_update AFTER UPDATE ON public.points REFERENCING OLD TABLE AS old_points NEW TABLE AS new_points FOR EACH STATEMENT EXECUTE FUNCTION points_revision_update()
  SQL
  execute <<~SQL
    CREATE OR REPLACE FUNCTION public.tracks_revision_delete()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF current_setting('dawarich.defer_revisions', true) = 'on' THEN RETURN NULL; END IF;
      INSERT INTO track_revisions (user_id, month, revision)
      SELECT changed.user_id, months.month::date, gen_random_uuid()
      FROM (SELECT user_id, start_at, end_at FROM old_tracks) AS changed
      CROSS JOIN LATERAL generate_series(
        date_trunc('month', changed.start_at), date_trunc('month', changed.end_at), interval '1 month'
      ) AS months(month)
      WHERE changed.user_id IS NOT NULL AND changed.start_at IS NOT NULL AND changed.end_at IS NOT NULL
      GROUP BY changed.user_id, months.month
      ORDER BY changed.user_id, months.month
      ON CONFLICT (user_id, month) DO UPDATE SET revision = EXCLUDED.revision;
      RETURN NULL;
    END;
    $function$

  SQL
  execute <<~SQL
    CREATE OR REPLACE FUNCTION public.tracks_revision_insert()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF current_setting('dawarich.defer_revisions', true) = 'on' THEN RETURN NULL; END IF;
      INSERT INTO track_revisions (user_id, month, revision)
      SELECT changed.user_id, months.month::date, gen_random_uuid()
      FROM (SELECT user_id, start_at, end_at FROM new_tracks) AS changed
      CROSS JOIN LATERAL generate_series(
        date_trunc('month', changed.start_at), date_trunc('month', changed.end_at), interval '1 month'
      ) AS months(month)
      WHERE changed.user_id IS NOT NULL AND changed.start_at IS NOT NULL AND changed.end_at IS NOT NULL
      GROUP BY changed.user_id, months.month
      ORDER BY changed.user_id, months.month
      ON CONFLICT (user_id, month) DO UPDATE SET revision = EXCLUDED.revision;
      RETURN NULL;
    END;
    $function$

  SQL
  execute <<~SQL
    CREATE OR REPLACE FUNCTION public.tracks_revision_truncate()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF current_setting('dawarich.defer_revisions', true) = 'on' THEN RETURN NULL; END IF;
      INSERT INTO track_revisions (user_id, month, revision)
      SELECT changed.user_id, months.month::date, gen_random_uuid()
      FROM (SELECT user_id, start_at, end_at FROM tracks) AS changed
      CROSS JOIN LATERAL generate_series(
        date_trunc('month', changed.start_at), date_trunc('month', changed.end_at), interval '1 month'
      ) AS months(month)
      WHERE changed.user_id IS NOT NULL AND changed.start_at IS NOT NULL AND changed.end_at IS NOT NULL
      GROUP BY changed.user_id, months.month
      ORDER BY changed.user_id, months.month
      ON CONFLICT (user_id, month) DO UPDATE SET revision = EXCLUDED.revision;
      RETURN NULL;
    END;
    $function$

  SQL
  execute <<~SQL
    CREATE OR REPLACE FUNCTION public.tracks_revision_update()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF current_setting('dawarich.defer_revisions', true) = 'on' THEN RETURN NULL; END IF;
      INSERT INTO track_revisions (user_id, month, revision)
      SELECT changed.user_id, months.month::date, gen_random_uuid()
      FROM (SELECT user_id, start_at, end_at FROM old_tracks UNION ALL SELECT user_id, start_at, end_at FROM new_tracks) AS changed
      CROSS JOIN LATERAL generate_series(
        date_trunc('month', changed.start_at), date_trunc('month', changed.end_at), interval '1 month'
      ) AS months(month)
      WHERE changed.user_id IS NOT NULL AND changed.start_at IS NOT NULL AND changed.end_at IS NOT NULL
      GROUP BY changed.user_id, months.month
      ORDER BY changed.user_id, months.month
      ON CONFLICT (user_id, month) DO UPDATE SET revision = EXCLUDED.revision;
      RETURN NULL;
    END;
    $function$

  SQL
  execute <<~SQL
    CREATE TRIGGER tracks_revision_delete AFTER DELETE ON public.tracks REFERENCING OLD TABLE AS old_tracks FOR EACH STATEMENT EXECUTE FUNCTION tracks_revision_delete()
  SQL
  execute <<~SQL
    CREATE TRIGGER tracks_revision_insert AFTER INSERT ON public.tracks REFERENCING NEW TABLE AS new_tracks FOR EACH STATEMENT EXECUTE FUNCTION tracks_revision_insert()
  SQL
  execute <<~SQL
    CREATE TRIGGER tracks_revision_truncate BEFORE TRUNCATE ON public.tracks FOR EACH STATEMENT EXECUTE FUNCTION tracks_revision_truncate()
  SQL
  execute <<~SQL
    CREATE TRIGGER tracks_revision_update AFTER UPDATE ON public.tracks REFERENCING OLD TABLE AS old_tracks NEW TABLE AS new_tracks FOR EACH STATEMENT EXECUTE FUNCTION tracks_revision_update()
  SQL
end
