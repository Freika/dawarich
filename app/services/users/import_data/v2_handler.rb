# frozen_string_literal: true

require 'oj'

# Users::ImportData::V2Handler - Handles import of v2 format archives
#
# V2 format structure:
# export.zip/
# ├── manifest.json              # Format version, counts, file listing
# ├── files/                     # Attached files (imports, exports, raw data archives)
# ├── settings.jsonl             # Single line
# ├── areas.jsonl                # One area per line
# ├── tags.jsonl                 # One tag per line
# ├── taggings.jsonl             # One tagging per line
# ├── imports.jsonl              # One import record per line
# ├── exports.jsonl              # One export record per line
# ├── trips.jsonl                # One trip per line
# ├── notes.jsonl                # One note per line
# ├── notifications.jsonl        # One notification per line
# ├── places.jsonl               # One place per line
# ├── raw_data_archives.jsonl    # One archive record per line
# ├── points/                    # Points split by year/month
# │   └── YYYY/
# │       └── YYYY-MM.jsonl
# ├── visits/                    # Visits split by started_at year/month
# │   └── YYYY/
# │       └── YYYY-MM.jsonl
# ├── stats/                     # Stats split by their year/month fields
# │   └── YYYY/
# │       └── YYYY-MM.jsonl
# ├── tracks/                    # Tracks split by start_at year/month
# │   └── YYYY/
# │       └── YYYY-MM.jsonl
# └── digests/                   # Digests split by year/month fields
#     └── YYYY/
#         └── YYYY-MM.jsonl

class Users::ImportData::V2Handler
  BATCH_SIZE = 5000
  MAX_BATCH_BYTES = 8.megabytes

  def initialize(user, import_directory, import_stats)
    @track_points = Users::ImportData::TrackPoints.new(user)
    @user = user
    @import_directory = import_directory
    @import_stats = import_stats
    @manifest = nil
  end

  def process
    Rails.logger.info "Processing v2 format archive for user #{user.id}"

    load_manifest

    # Import in dependency order
    import_settings
    import_places
    import_areas
    import_tags
    import_taggings
    import_imports
    import_exports
    import_trips
    import_stats_from_files
    import_digests_from_files
    import_notifications
    import_visits_from_files
    import_notes
    import_tracks_from_files
    import_points_from_files
    import_raw_data_archives

    Rails.logger.info "V2 data import completed. Stats: #{import_stats}"
  end

  def expected_counts
    @manifest&.dig('counts')
  end

  private

  attr_reader :track_points, :user, :import_directory, :import_stats

  def load_manifest
    manifest_path = import_directory.join('manifest.json')
    unless File.exist?(manifest_path)
      raise StandardError,
            I18n.t('services.users.import_data.v2_handler.manifest_missing')
    end

    @manifest = JSON.parse(File.read(manifest_path))
    Rails.logger.info "Loaded manifest: format_version=#{@manifest['format_version']}, " \
                      "dawarich_version=#{@manifest['dawarich_version']}, " \
                      "exported_at=#{@manifest['exported_at']}"
  end

  def import_settings
    settings_path = import_directory.join('settings.jsonl')
    return unless File.exist?(settings_path)

    line = each_jsonl_line(settings_path).first
    return unless line

    Users::ImportData::Settings.new(user, Oj.load(line, mode: :strict)).call
    import_stats[:settings_updated] = true
    Rails.logger.debug 'Imported settings'
  end

  def import_areas
    path = import_directory.join('areas.jsonl')
    return unless path.file?

    # Keep one reference map for visits, including ambiguous names across batches.
    areas = each_jsonl_line(path).lazy.map { |line| Oj.load(line, mode: :strict) }
    importer = Users::ImportData::Areas.new(user, areas)
    import_stats[:areas_created] += importer.call
    @legacy_area_place_references = importer.place_references_by_id
    @legacy_area_places_by_name = importer.place_references_by_name
  end

  def import_places
    import_jsonl_file('places.jsonl') do |batch|
      import_stats[:places_created] += Users::ImportData::Places.new(user, batch).call.to_i
    end
  end

  def import_tags
    import_jsonl_file('tags.jsonl') do |tags_data|
      tags_created = Users::ImportData::Tags.new(user, tags_data).call.to_i
      import_stats[:tags_created] += tags_created
    end
  end

  def import_taggings
    import_jsonl_file('taggings.jsonl') do |taggings_data|
      taggings_created = Users::ImportData::Taggings.new(user, taggings_data).call.to_i
      import_stats[:taggings_created] += taggings_created
    end
  end

  def import_imports
    import_jsonl_file('imports.jsonl') do |imports_data|
      imports_created, files_restored = Users::ImportData::Imports.new(
        user, imports_data, import_directory.join('files')
      ).call
      import_stats[:imports_created] += imports_created.to_i
      import_stats[:files_restored] += files_restored.to_i
    end
  end

  def import_exports
    import_jsonl_file('exports.jsonl') do |exports_data|
      exports_created, files_restored = Users::ImportData::Exports.new(
        user, exports_data, import_directory.join('files')
      ).call
      import_stats[:exports_created] += exports_created.to_i
      import_stats[:files_restored] += files_restored.to_i
    end
  end

  def import_trips
    import_jsonl_file('trips.jsonl') do |trips_data|
      trips_created = Users::ImportData::Trips.new(user, trips_data).call.to_i
      import_stats[:trips_created] += trips_created
    end
  end

  # After trips, places and visits: a note is re-attached to an imported record.
  def import_notes
    import_jsonl_file('notes.jsonl') do |notes_data|
      import_stats[:notes_created] += Users::ImportData::Notes.new(user, notes_data).call.to_i
    end
  end

  def import_notifications
    import_jsonl_file('notifications.jsonl') do |notifications_data|
      notifications_created = Users::ImportData::Notifications.new(user, notifications_data).call.to_i
      import_stats[:notifications_created] += notifications_created
    end
  end

  def import_stats_from_files
    import_section('stats') do |batch|
      import_stats[:stats_created] += Users::ImportData::Stats.new(user, batch).call.to_i
    end
  end

  def import_digests_from_files
    import_section('digests') do |batch|
      import_stats[:digests_created] += Users::ImportData::Digests.new(user, batch).call.to_i
    end
  end

  def import_tracks_from_files
    import_section('tracks') do |batch|
      tracks = Users::ImportData::Tracks.new(user, batch)
      import_stats[:tracks_created] += tracks.call(&track_points.method(:register)).to_i
    end
  end

  def import_raw_data_archives
    import_jsonl_file('raw_data_archives.jsonl') do |archives_data|
      archives_created, files_restored = Users::ImportData::RawDataArchives.new(
        user, archives_data, import_directory.join('files')
      ).call
      import_stats[:raw_data_archives_created] += archives_created.to_i
      import_stats[:files_restored] += files_restored.to_i
    end
  end

  def import_visits_from_files
    import_section('visits') { |batch| import_visits_batch(batch) }
  end

  def import_visits_batch(batch)
    visits_created = Users::ImportData::Visits.new(
      user,
      batch,
      legacy_area_place_references: @legacy_area_place_references || {},
      legacy_area_places_by_name: @legacy_area_places_by_name || {}
    ).call.to_i
    import_stats[:visits_created] += visits_created
  end

  def import_points_from_files
    importer = nil
    import_section('points') do |batch|
      importer ||= Users::ImportData::Points.new(user, nil, batch_size: BATCH_SIZE, track_points:)
      importer.add_batch(batch)
    end
    import_stats[:points_created] = importer.finalize.to_i if importer
  end

  def import_section(section, &block)
    files = @manifest.dig('files', section)
    return import_jsonl_file("#{section}.jsonl", &block) if files.blank?

    files.sort.each do |relative_path|
      path = safe_manifest_path(relative_path)
      next unless path&.file?

      each_jsonl_batch(path, &block)
    end
  end

  def import_jsonl_file(filename, &block)
    path = import_directory.join(filename)
    each_jsonl_batch(path, &block) if path.file?
  end

  def each_jsonl_batch(path)
    batch = []
    bytes = 0
    each_jsonl_line(path) do |line|
      if batch.size >= BATCH_SIZE || bytes + line.bytesize > MAX_BATCH_BYTES
        yield batch
        batch = []
        bytes = 0
      end
      batch << Oj.load(line, mode: :strict)
      bytes += line.bytesize
    end
    yield batch if batch.any?
  end

  def each_jsonl_line(path)
    return enum_for(__method__, path) unless block_given?

    # Limit the read itself so a missing newline cannot allocate a whole file.
    File.foreach(path, MAX_BATCH_BYTES + 1) do |line|
      raise 'JSONL record exceeds maximum allowed size' if line.bytesize > MAX_BATCH_BYTES
      next if line.blank?

      yield line
    end
  end

  def safe_manifest_path(relative_path)
    safe = Users::ImportData::PathSafety.safe_relative_path(import_directory, relative_path)
    Rails.logger.warn "Rejecting unsafe manifest path: #{relative_path.inspect}" if safe.nil?
    safe
  end
end
