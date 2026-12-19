# frozen_string_literal: true

module EnhancedImport
  module Writers
    class PlaceWriter
      def initialize(user, import, source: :photon)
        @user = user
        @import = import
        @source = source
      end

      NEARBY_METERS = 75
      # Before 1.26.0 every Google stop without an ID went to one place, wherever it was, so that
      # place is near no stop in particular and one address can't be right for it.
      SHARED_GOOGLE_ID = 'google:'

      def upsert(extracted)
        renamed = nil
        existing = find_own_place(extracted) || find_by_external_id(extracted)
        existing ||= (renamed = find_renamed_waypoint(extracted))
        existing ||= find_nearby(extracted)

        if existing
          claim(existing)
          renamed ? adopt_rename(existing, extracted) : adopt_identity(existing, extracted)
          adopt_name(existing, extracted)
          attach_tag(existing, extracted)
          return [existing, false]
        end

        place = Place.create!(
          user_id: @user.id,
          import_id: @import.id,
          name: place_name(extracted),
          latitude: extracted.latitude,
          longitude: extracted.longitude,
          lonlat: "POINT(#{extracted.longitude} #{extracted.latitude})",
          source: @source,
          geodata: build_geodata(extracted)
        )
        claim(place)
        attach_tag(place, extracted)
        [place, true]
      rescue ActiveRecord::RecordNotUnique
        existing = find_by_external_id(extracted)
        if existing
          claim(existing)
          attach_tag(existing, extracted)
        end
        [existing, false]
      end

      # For a Place this run created for a visit that turned out to be at another.
      def discard(place)
        claimed_ids.delete(place.id)
        Places::DeleteIfOrphan.call(place.id)
      end

      # Places of this run that still wait for a name.
      def unnamed_place_ids
        @user.places.where(id: claimed_ids.to_a, name: Place::DEFAULT_NAME).ids
      end

      private

      NAME_LIMIT = 255
      SAME_PIN_METERS = 1
      SAME_PIN_CANDIDATE_LIMIT = 10

      def claim(place)
        claimed_ids << place.id
      end

      def claimed_ids
        @claimed_ids ||= Set.new
      end

      def find_renamed_waypoint(extracted)
        return unless @source.to_s == 'gpx_waypoint'

        rows = Place.where(user_id: @user.id, source: Place.sources[:gpx_waypoint])
                    .where(
                      'ST_DWithin(places.lonlat::geography, ST_SetSRID(ST_MakePoint(?, ?), 4326)::geography, ?)',
                      extracted.longitude.to_f, extracted.latitude.to_f, SAME_PIN_METERS
                    )
                    .limit(SAME_PIN_CANDIDATE_LIMIT).to_a
        return if rows.size >= SAME_PIN_CANDIDATE_LIMIT

        candidates = rows.reject { |place| claimed_ids.include?(place.id) }
        candidates.first if candidates.size == 1
      end

      def adopt_rename(place, extracted)
        attributes = {
          geodata: (place.geodata || {}).merge('external_place_id' => extracted.external_place_id),
          updated_at: Time.current
        }
        attributes[:name] = place_name(extracted) unless place.name_locked?
        previous_name = place.name

        place.update_columns(attributes)
        place.carry_name_to_visits(previous_name) if place.name != previous_name
      rescue ActiveRecord::RecordNotUnique
        nil
      end

      def place_name(extracted)
        extracted.name.presence&.truncate(NAME_LIMIT) || 'Unknown'
      end

      def adopt_identity(place, extracted)
        return if extracted.external_place_id.blank?

        geodata = place.geodata || {}
        return if geodata['external_place_id'].present?
        return if find_by_external_id(extracted)

        place.update_columns(
          geodata: geodata.merge('external_place_id' => extracted.external_place_id),
          updated_at: Time.current
        )
      rescue ActiveRecord::RecordNotUnique
        nil
      end

      # The same stop can come without a name first and with one later on.
      def adopt_name(place, extracted)
        return if unnamed?(extracted) || place.name != Place::DEFAULT_NAME

        place.machine_named = true
        place.update!(name: place_name(extracted))
      end

      def unnamed?(extracted)
        extracted.name == Place::DEFAULT_NAME
      end

      def attach_tag(place, extracted)
        return if extracted.tag_name.blank?

        tag = existing_tag(extracted.tag_name) || create_tag(extracted)
        return if tag.nil?
        return if tag.privacy_zone?

        place.add_tag(tag)
      end

      def existing_tag(name)
        key = name.downcase
        return tag_cache[key] if tag_cache.key?(key)

        tag_cache[key] = @user.tags.where('LOWER(tags.name) = ?', key).first
      end

      def tag_cache
        @tag_cache ||= {}
      end

      def create_tag(extracted)
        tag = @user.tags.create!(name: extracted.tag_name, color: extracted.tag_color)
        tag_cache[extracted.tag_name.downcase] = tag
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        tag_cache.delete(extracted.tag_name.downcase)
        existing_tag(extracted.tag_name)
      end

      def find_by_external_id(extracted)
        Place.where(user_id: @user.id)
             .where("geodata ->> 'external_place_id' = ?", extracted.external_place_id)
             .first
      end

      # A Home or Work stop belongs to the Place the user already has for it,
      # whatever that Place is called.
      def find_own_place(extracted)
        return if extracted.own_place.nil?

        own_places = extracted.own_place == :home ? @user.places.with_home : Tag.work_tag(@user)&.places
        reach = 'GREATEST(places.visit_radius, :nearby)'
        (own_places && nearest(own_places.not_archived, extracted, radius: reach)) ||
          find_named(OwnPlace.names_in_any_locale(extracted.own_place), extracted)
      end

      # Without this, a Google "Home" lands on the map beside the place Dawarich
      # already geocoded at the same spot. Names must agree before reusing a row,
      # or two genuinely different places within 75 m would collapse into one.
      def find_nearby(extracted)
        return find_around_unnamed(extracted) if unnamed?(extracted)

        name = extracted.name.to_s.strip
        find_named([name.downcase], extracted) if name.present?
      end

      def find_named(names, extracted)
        nearest(Place.where(user_id: @user.id).where('LOWER(places.name) IN (?)', names), extracted)
      end

      # An unnamed stop has no name to agree on, so it goes to the Place whose
      # radius it is in, as a recorded visit would. Not to one imported from
      # this provider as another place: those two stay apart.
      def find_around_unnamed(extracted)
        candidates = @user.places.not_archived.containing(extracted.latitude.to_f, extracted.longitude.to_f)
                          .where("COALESCE(places.geodata ->> 'external_place_id', '') <> ?", SHARED_GOOGLE_ID)
        provider = extracted.external_place_id.to_s[/\A[^:]+:/]
        if provider
          candidates = candidates.where(
            "places.import_id IS NULL OR COALESCE(places.geodata ->> 'external_place_id', '') NOT LIKE ?",
            "#{provider}%"
          )
        end

        nearest(candidates, extracted)
      end

      def nearest(places, extracted, radius: ':nearby')
        position = { lon: extracted.longitude.to_f, lat: extracted.latitude.to_f }
        point = 'ST_SetSRID(ST_MakePoint(:lon, :lat), 4326)::geography'

        places.where("ST_DWithin(places.lonlat::geography, #{point}, #{radius})", nearby: NEARBY_METERS, **position)
              .order(Arel.sql(Place.sanitize_sql_array(["places.lonlat::geography <-> #{point}", position])))
              .first
      end

      def build_geodata(extracted)
        {
          'external_place_id' => extracted.external_place_id,
          'semantic_type' => extracted.semantic_type
        }.merge(extracted.geodata_extras || {}).compact
      end
    end
  end
end
