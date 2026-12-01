# frozen_string_literal: true

module Places
  class Merge
    class VisitConflict < StandardError
      attr_reader :conflicts

      def initialize(conflicts)
        @conflicts = conflicts
        super('Visits with the same start time prevent this Place merge')
      end

      def user_message
        conflict = conflicts.first
        I18n.t('controllers.places.merge_visit_conflict', first_id: conflict[:survivor_id],
                                                          second_id: conflict[:duplicate_id],
                                                          started_at: I18n.l(conflict[:started_at], format: :long))
      end
    end

    def initialize(user:, survivor:, duplicate:)
      @user = user
      @survivor = survivor
      @duplicate = duplicate
    end

    def call
      validate!

      homes_moved = 0
      Place.transaction do
        lock_places!
        merge_visits
        merge_suggestions
        merge_tags
        merge_timeline_notes
        merge_legacy_mappings
        homes_moved = merge_homes
        Achievements::MergeSelections.call(survivor, duplicate)
        geofence = merge_geofence

        merged_attributes = {
          note: merge_text(survivor.note, duplicate.note),
          geodata: duplicate.geodata.deep_merge(survivor.geodata)
        }
        merged_attributes[:geofence] = true if geofence
        if survivor.photon? && (!duplicate.photon? || duplicate.name_locked?)
          merged_attributes.merge!(source: :manual, name_locked_at: survivor.name_locked_at || Time.current)
        end

        duplicate.destroy!
        survivor.update!(merged_attributes)
      end
      Trips::DetectJob.schedule(user.id) if homes_moved.positive?

      survivor.reload
    end

    private

    attr_reader :user, :survivor, :duplicate

    def validate!
      raise ArgumentError, 'Places must be different' if survivor.id == duplicate.id
      return if survivor.user_id == user.id && duplicate.user_id == user.id

      raise ActiveRecord::RecordNotFound, 'Place not found'
    end

    def lock_places!
      Place.where(id: [survivor.id, duplicate.id]).order(:id).lock.load
    end

    def merge_visits
      collisions = visit_collisions
      active = collisions.reject { |pair| pair.any?(&:soft_deleted?) }
      conflict_details = active.map do |visit, other|
        { duplicate_id: visit.id, survivor_id: other.id, started_at: visit.started_at }
      end
      raise VisitConflict, conflict_details if conflict_details.any?

      collisions.each do |visit, other|
        visit.soft_deleted? ? drop_tombstone(visit, keep: other) : drop_tombstone(other, keep: visit)
      end
      duplicate.visits.update_all(place_id: survivor.id)
    end

    # [duplicate visit, survivor visit] pairs that the unique
    # (user_id, started_at, place_id) index would not allow on one place.
    def visit_collisions
      survivor_visits = survivor.visits.where(started_at: duplicate.visits.select(:started_at)).index_by(&:started_at)
      duplicate.visits.order(:started_at).filter_map do |visit|
        other = survivor_visits[visit.started_at]
        [visit, other] if other
      end
    end

    # A deleted visit is only a tombstone against re-detection; the other visit
    # at the same start on the same place does that job, so the tombstone goes.
    # Its notes move to the visit that stays.
    def drop_tombstone(tombstone, keep:)
      tombstone.notes.update_all(attachable_id: keep.id)
      tombstone.destroy!
    end

    def merge_suggestions
      duplicate.place_visits.find_each do |suggestion|
        PlaceVisit.find_or_create_by!(visit_id: suggestion.visit_id, place_id: survivor.id)
      end
      duplicate.place_visits.delete_all
    end

    def merge_tags
      missing_tag_ids = duplicate.tag_ids - survivor.tag_ids
      survivor.tag_ids = survivor.tag_ids + missing_tag_ids if missing_tag_ids.any?
    end

    def merge_timeline_notes
      duplicate.notes.order(:id).find_each do |note|
        existing = survivor.notes.find_by('CAST(noted_at AS date) = ?', note.noted_at.utc.to_date)
        body = merge_text(existing&.body, note.body)
        if existing && body.length <= Note::MAX_BODY_LENGTH
          existing.update!(title: merge_text(existing.title, note.title), body:)
          note.destroy!
        else
          note.update!(attachable: existing ? nil : survivor)
        end
      end
    end

    def merge_legacy_mappings
      LegacyAreaPlaceMapping.where(place_id: duplicate.id).update_all(place_id: survivor.id)
    end

    def merge_homes
      Home.where(place_id: duplicate.id).update_all(place_id: survivor.id, updated_at: Time.current)
    end

    def merge_geofence
      GeofenceEvent.where(place_id: duplicate.id).update_all(place_id: survivor.id, place_name: survivor.name)
      return false unless duplicate.geofence?

      Webhook.where(user_id: user.id).where('? = ANY(place_ids)', duplicate.id).update_all(
        ['place_ids = ARRAY(SELECT DISTINCT unnest(array_replace(place_ids, ?, ?)))', duplicate.id, survivor.id]
      )
      GeofenceEvents::PlaceState.forget(duplicate)
      duplicate.update_columns(geofence: false)
      true
    end

    def merge_text(primary, secondary)
      [primary, secondary].compact_blank.uniq.join("\n\n").presence
    end
  end
end
