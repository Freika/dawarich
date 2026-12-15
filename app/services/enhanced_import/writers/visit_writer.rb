# frozen_string_literal: true

module EnhancedImport
  module Writers
    class VisitWriter
      def initialize(user, import)
        @user = user
        @import = import
      end

      def upsert(extracted, place)
        return nil if place.nil?

        existing = find_existing(extracted, place)
        return [claim(existing), false] if existing

        visit = Visit.create!(
          user_id: @user.id,
          import_id: @import.id,
          place_id: place.id,
          started_at: extracted.started_at,
          ended_at: extracted.ended_at,
          duration: (extracted.duration_seconds / 60.0).round,
          name: (extracted.name.presence unless extracted.name == place.name),
          location_label: place.name,
          status: 0
        )
        [claim(visit), true]
      rescue ActiveRecord::RecordInvalid
        [nil, false]
      rescue ActiveRecord::RecordNotUnique
        existing = Visit.where(
          user_id: @user.id,
          started_at: extracted.started_at,
          place_id: place.id
        ).first
        [existing, false]
      end

      private

      def find_existing(extracted, place)
        visits = Visit.where(user_id: @user.id, started_at: extracted.started_at)

        visits.find_by(place_id: place.id) || find_at_other_place(visits, extracted)&.tap do |visit|
          # The user deleted its Place and extracts the stop again.
          visit.update!(place:, location_label: place.name) if visit.place_id.nil? && !visit.tombstone?
        end
      end

      # A visit from the same kind of Google file can sit at another Place by
      # now: the user moved it, or the Place its stop belongs to has changed.
      # Two stops of one file with the same times are two visits, so one visit
      # answers for one stop.
      def find_at_other_place(visits, extracted)
        return unless @import.google_phone_takeout? || @import.google_semantic_history?

        visits.where(ended_at: extracted.ended_at, import_id: @user.imports.where(source: @import.source).select(:id))
              .find { |visit| claimed_ids.exclude?(visit.id) }
      end

      def claim(visit)
        claimed_ids << visit.id
        visit
      end

      def claimed_ids
        @claimed_ids ||= Set.new
      end
    end
  end
end
