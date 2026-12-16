# frozen_string_literal: true

# Before 1.26.0, Google Timeline imports named every place and visit after Google's category,
# such as "Unknown" or "Searched Address" (#4046). These places get the name of a place without
# one and are then looked up like any other. "Home" and "Work" read as names and stay.
# Safe to run again: it also looks up Google places that are still unnamed.
class DataMigrations::RenameGoogleCategoryPlacesJob < ApplicationJob
  queue_as :low_priority

  CATEGORIES = %w[UNKNOWN SEARCHED_ADDRESS ALIASED_LOCATION FREQUENT_PLACE].freeze
  CATEGORY_SQL = "UPPER(REPLACE(%s, ' ', '_')) IN (?)"
  BATCH_SIZE = 100

  # The lookup keeps the place where it is: visits may already hang on its position.
  def perform
    clear_visit_names

    places.in_batches(of: BATCH_SIZE) do |batch|
      unnamed = batch.select { |place| rename(place) }
      ActiveJob.perform_all_later(
        unnamed.select { |place| lookup?(place) }.map { |place| Places::NameFetchingJob.new(place.id) }
      )
    end
  end

  private

  def places
    Place.where("geodata ->> 'external_place_id' LIKE 'google:%'")
         .where("#{format(CATEGORY_SQL, 'name')} OR name = ?", CATEGORIES, Place::DEFAULT_NAME)
  end

  # A visit shows its own name before the name of its place. The place shared by all stops
  # without a Google ID is named after the first of them, so its name is wrong for the others.
  def clear_visit_names
    visits = Visit.where(import_id: Import.where(source: %i[google_phone_takeout google_semantic_history]))

    categorised = visits.where(format(CATEGORY_SQL, 'name'), CATEGORIES)
    shared = Place.where("geodata ->> 'external_place_id' = ?", EnhancedImport::Writers::PlaceWriter::SHARED_GOOGLE_ID)

    categorised.where(place_id: shared).in_batches.update_all(name: Place::DEFAULT_NAME)
    categorised.in_batches.update_all(name: nil)
    visits.where(format(CATEGORY_SQL, 'location_label'), CATEGORIES)
          .in_batches.update_all(location_label: Place::DEFAULT_NAME)
  end

  def lookup?(place)
    @geocoder ||= Hash.new { |known, id| known[id] = Geocoding::Config.for(id).enabled? }

    @geocoder[place.user_id] &&
      place.geodata['external_place_id'] != EnhancedImport::Writers::PlaceWriter::SHARED_GOOGLE_ID
  end

  # The save also clears the name lock an earlier upgrade put on these names.
  def rename(place)
    return true if place.name == Place::DEFAULT_NAME

    previous_name = place.name
    Place.transaction do
      place.update!(name: Place::DEFAULT_NAME)
      place.visits.where(location_label: previous_name).update_all(location_label: Place::DEFAULT_NAME)
    end
    true
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.warn("[#{self.class}] place_id=#{place.id} skipped: #{e.message}")
    false
  end
end
