# frozen_string_literal: true

# Old restore jobs wrote the outcome to notifications but left the upload in
# created. Notifications have no import_id, so skip overlapping uploads and
# missing or conflicting outcomes. Never open an archive or replay its job.
class RepairAccountArchiveImports < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Historical titles, independent of changes to the translations after release.
  COMPLETED = [
    'Data import completed', 'Datenimport abgeschlossen', 'Importación de datos completada',
    "L'importation de données est terminée", 'Import danych zakończony', 'Importació de dades completada',
    '数据导入完成', 'Импорт данных завершён'
  ].freeze
  FAILED = [
    'Data import failed', 'Datenimport fehlgeschlagen', 'No se pudieron importar los datos',
    "L'importation de données a échoué", "Échec de l'importation des données", 'Import danych nie powiódł się',
    'La importació de dades ha fallat', '数据导入失败', 'Импорт данных не удался'
  ].freeze

  # The summary inside the localized message was always in English.
  SUMMARY = /[(（]([0-9]{1,10}) points, [0-9]+ visits, [0-9]+ places, [0-9]+ trips(?:, [0-9]+ [a-z ]+)*[)）][.。]\z/

  def up
    repaired = candidates.sum do |row|
      changes = outcome(row)
      next 0 unless changes

      # Match Users::DataLock. Each UPDATE takes a nonblocking exclusive lock
      # for one statement, so an active restore or account deletion wins.
      key = 0x4441_5741_0000_0000 | row.fetch('user_id')
      connection.update(<<~SQL)
        UPDATE imports SET #{changes}, updated_at = CURRENT_TIMESTAMP
        WHERE id = #{row.fetch('id')} AND user_id = #{row.fetch('user_id')}
          AND source = 8 AND status = 0 AND processing_started_at IS NULL
          AND updated_at = #{connection.quote(row.fetch('updated_at'))}
          AND pg_try_advisory_xact_lock(#{key})
      SQL
    end
    say "Repaired #{repaired} account archive imports"
  end

  # Reopening a finished upload would make it eligible for another restore.
  def down; end

  private

  def outcome(row)
    title = row.fetch('title')
    content = row.fetch('content')
    if row.fetch('kind') == 2 && FAILED.include?(title)
      return "status = 3, error_message = #{connection.quote(content)}"
    end
    return unless row.fetch('kind').zero? && COMPLETED.include?(title)

    count = content[SUMMARY, 1]
    return unless count && count.to_i <= 2_147_483_647

    # Only inserted rows were recorded. The attempt and duplicate counts are unknown.
    "status = 2, processed = #{count}, points_count = #{count}, raw_points = NULL, doubles = NULL"
  end

  def candidates
    titles = (COMPLETED + FAILED).map { |title| connection.quote(title) }.join(', ')
    # A direct upload's blob predates its import. Files recreated from the
    # archive have a new blob and the original, historical import timestamp.
    # Notifications copied from a backup retain created_at but get a fresh
    # updated_at. A local notification is only touched when opened.
    connection.select_all(<<~SQL)
      SELECT * FROM (
        SELECT i.id, i.user_id, i.updated_at, n.title, n.kind, n.content,
               (n.updated_at = n.created_at OR n.updated_at BETWEEN n.read_at AND n.read_at + INTERVAL '1 second')
                 AS local_notice,
               COUNT(*) OVER (PARTITION BY i.id) AS outcomes
        FROM imports i
        JOIN users u ON u.id = i.user_id AND u.deleted_at IS NULL
        JOIN active_storage_attachments a ON a.record_id = i.id AND a.record_type = 'Import' AND a.name = 'file'
        JOIN active_storage_blobs b ON b.id = a.blob_id AND b.created_at <= i.created_at
        JOIN notifications n ON n.user_id = i.user_id AND n.title IN (#{titles})
          AND n.created_at >= GREATEST(i.created_at, a.created_at) AND n.created_at < i.created_at + INTERVAL '1 day'
        WHERE i.source = 8 AND i.status = 0 AND NOT i.demo
          AND i.processing_started_at IS NULL AND i.error_message IS NULL
          AND i.processed = 0 AND i.points_count = 0 AND i.raw_points = 0 AND i.doubles = 0
          AND GREATEST(i.created_at, i.updated_at) < CURRENT_TIMESTAMP - INTERVAL '1 day'
          AND NOT EXISTS (
            SELECT 1 FROM imports other
            WHERE other.user_id = i.user_id AND other.source = 8 AND other.id <> i.id
              AND other.created_at BETWEEN i.created_at - INTERVAL '1 day' AND i.created_at + INTERVAL '1 day'
          )
      ) matched WHERE outcomes = 1 AND local_notice
    SQL
  end
end
