# frozen_string_literal: true

module Imports
  module BulkInsertable
    extend ActiveSupport::Concern

    private

    def bulk_insert_points(batch)
      return 0 if batch.empty?

      valid = reject_invalid_coordinates(batch.compact)
      unique_batch = valid.uniq { |record| [record[:lonlat], record[:timestamp], record[:user_id]] }
      return 0 if unique_batch.empty?

      dimension_resolver.stamp(unique_batch)

      result = Point.upsert_all(
        unique_batch,
        unique_by: %i[user_id timestamp lonlat],
        returning: Arel.sql('id'),
        on_duplicate: :skip
      )

      inserted = result.length
      skipped  = unique_batch.length - inserted
      record_batch_counters(unique_batch.length, skipped)

      if inserted.positive?
        Points::TileEpoch.bump(import.user_id, timestamps: unique_batch.map { |record| record[:timestamp] })
        # GeoJSON and Phone Takeout wrap the whole import in a transaction and
        # invalidate years_tracked after commit, so a concurrent reader cannot
        # recache the pre-commit years for a day.
        Cache::InvalidateUserCaches.new(import.user_id).invalidate_years_tracked unless atomic_bulk_insert?
      end

      inserted
    rescue StandardError => e
      raise if atomic_bulk_insert?

      on_bulk_insert_error(e)
      create_import_error_notification("Failed to process #{importer_name} data: #{e.message}")
      0
    end

    # Memoised across batches: one import usually carries a single
    # device/importer combo, so the resolver's cache turns the whole run into
    # one lookup instead of one per batch.
    def dimension_resolver
      @dimension_resolver ||= Points::DimensionResolver.new
    end

    # Importers that wrap the whole import in a transaction override this to true, so an
    # insert failure propagates and rolls back cleanly instead of poisoning the transaction
    # (a swallowed error would leave the connection aborted for the notification write).
    def atomic_bulk_insert?
      false
    end

    def reject_invalid_coordinates(records)
      lonlat_type = Point.type_for_attribute(:lonlat)
      valid = records.select do |record|
        value = record[:lonlat]
        Points::Coordinates.valid_lonlat?(value, exclude_null_island: true) && lonlat_type.cast(value)
      end

      skipped = records.size - valid.size
      Rails.logger.warn("[#{importer_name}] skipped #{skipped} invalid or Null Island points") if skipped.positive?
      valid
    end

    def record_batch_counters(attempted, skipped)
      counters = { raw_points: attempted }
      counters[:doubles] = skipped if skipped.positive?
      Import.update_counters(import.id, counters)
    end

    def create_import_error_notification(message)
      I18n.with_locale(import.user.locale) do
        Notifications::Create.new(
          user: import.user,
          kind: :error,
          title: I18n.t('services.imports.bulk_insertable.importer_name_import_error', importer_name: importer_name),
          content: message,
          action_path: Notifications.paths.imports_path
        ).call
      end
    end

    # Override in subclasses to add custom error handling (e.g. ExceptionReporter)
    def on_bulk_insert_error(exception); end

    def importer_name
      self.class.name.split('::').first
    end
  end
end
