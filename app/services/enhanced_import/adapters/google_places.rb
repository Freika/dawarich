# frozen_string_literal: true

module EnhancedImport
  module Adapters
    # Google files every stop under a category. A category is not a name: only
    # Home and Work read as one, any other stop stays unnamed until it is
    # geocoded. Frequent places carry the category in their label.
    module GooglePlaces
      OWN_PLACES = { 'HOME' => :home, 'WORK' => :work }.freeze
      CATEGORIES = [*OWN_PLACES.keys, 'UNKNOWN', 'SEARCHED_ADDRESS', 'ALIASED_LOCATION', 'FREQUENT_PLACE'].freeze

      private

      def build_google_place(place_id:, coords:, name: nil, semantic_type: nil)
        category = google_category(semantic_type)
        name_category = google_category(name)
        if CATEGORIES.include?(name_category)
          name = nil
          category = name_category unless OWN_PLACES.key?(category)
        end
        own_place = OWN_PLACES[category]

        Extracted::Place.new(
          external_place_id: ("google:#{place_id}" if place_id.present?),
          name: name.presence || own_place_name(own_place) || ::Place::DEFAULT_NAME,
          latitude: coords[0],
          longitude: coords[1],
          semantic_type: semantic_type,
          own_place: own_place
        )
      end

      def google_category(value)
        value.to_s.strip.upcase.tr(' ', '_').sub(/\ATYPE_/, '').sub(/\AINFERRED_/, '')
      end

      def own_place_name(own_place)
        OwnPlace.name(own_place, locale: import.user.locale) if own_place
      end
    end
  end
end
