# frozen_string_literal: true

module EnhancedImport
  # The two stop categories that stand for a place of the user's own.
  module OwnPlace
    NAME_KEYS = {
      home: 'trip_detection.home_place_name',
      work: 'places.shortcuts.work_place_name'
    }.freeze

    def self.name(kind, locale:)
      I18n.t(NAME_KEYS.fetch(kind), locale:)
    end

    def self.names_in_any_locale(kind)
      I18n.available_locales.map { |locale| name(kind, locale:).downcase }.uniq
    end
  end
end
