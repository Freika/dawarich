# frozen_string_literal: true

module EnhancedImport
  module Adapters
    class GooglePhoneTakeoutAdapter < BaseAdapter
      SOURCE_LABEL = 'google_phone_takeout'

      # Timeline.json runs to hundreds of megabytes; the point importer streams it
      # for that reason and so does this, rather than materialising the whole
      # object graph in a Sidekiq worker.
      def translate(&block)
        return enum_for(:translate) unless block_given?

        profile = nil

        handler = GoogleMaps::PhoneTakeoutStreamHandler.new(
          on_entry: ->(section, value) { emit_segment(section, value, &block) },
          on_profile: ->(value) { profile = value }
        )

        stream_file { |io| Imports::SajParser.parse(io, handler) }

        Array(profile&.dig('frequentPlaces')).each do |place|
          extracted_place = build_frequent_place(place)
          yield extracted_place if extracted_place
        end
      end

      private

      def emit_segment(section, value)
        return unless %i[semantic_segment raw_array].include?(section)
        return unless value.is_a?(Hash)

        visit = build_visit(value)
        yield visit if visit

        track = build_track(value)
        yield track if track
      end

      include Imports::ActivityTypeMapping
      include GooglePlaces

      def build_track(segment)
        activity = segment['activity']
        return nil unless activity.is_a?(Hash)

        candidate = activity['topCandidate']
        mode = google_phone_mode(candidate)
        return nil if mode.blank?

        started_at = parse_time(segment['startTime'])
        ended_at   = parse_time(segment['endTime'])
        return nil if started_at.nil? || ended_at.nil?

        Extracted::Track.new(
          tracker_id: "import-#{import.id}-activity-#{started_at.to_i}",
          start_at: started_at,
          end_at: ended_at,
          distance_m: activity['distanceMeters']&.to_i,
          transportation_mode: mode,
          confidence: candidate['probability'],
          source_label: SOURCE_LABEL,
          segments: [
            Extracted::TrackSegment.new(
              start_index: 0,
              end_index: 0,
              transportation_mode: mode,
              confidence: candidate['probability'],
              source_label: SOURCE_LABEL
            )
          ]
        )
      end

      def build_visit(segment)
        visit = segment['visit']
        return unless visit.is_a?(Hash)

        candidate = visit['topCandidate']
        return unless candidate.is_a?(Hash)

        coords = visit_coordinates(candidate['placeLocation'])
        return nil if coords.nil?

        started_at = parse_time(segment['startTime'])
        ended_at   = parse_time(segment['endTime'])
        return unless started_at && ended_at && ended_at > started_at

        place = build_google_place(
          place_id: candidate['placeId'] || candidate['placeID'], coords:, semantic_type: candidate['semanticType']
        )

        Extracted::Visit.new(
          started_at: started_at,
          ended_at: ended_at,
          place: place,
          confidence: candidate['probability'],
          source_label: SOURCE_LABEL
        )
      end

      def visit_coordinates(location)
        return parse_lat_lng(location['latLng']) if location.is_a?(Hash)
        return unless location.is_a?(String) && location.start_with?('geo:')

        lat, lon = location.delete_prefix('geo:').split(',', 3).first(2).map { |part| Float(part, exception: false) }
        [lat, lon] if lat&.between?(-90, 90) && lon&.between?(-180, 180)
      end

      def parse_time(value)
        return unless value.is_a?(String) && value.present?

        Time.zone.parse(value)
      rescue ArgumentError
        nil
      end

      def build_frequent_place(place)
        return nil if place.blank?
        return nil if place['placeId'].blank?

        coords = parse_lat_lng(place['placeLocation']) || parse_e7_pair(place)
        return nil if coords.nil?

        build_google_place(
          place_id: place['placeId'], coords:, name: place['label'].presence || place['name'],
          semantic_type: place['semanticType'] || 'FREQUENT_PLACE'
        )
      end

      def parse_e7_pair(place)
        latitude  = parse_e7(place['latitudeE7'])
        longitude = parse_e7(place['longitudeE7'])
        return nil if latitude.nil? || longitude.nil?

        [latitude, longitude]
      end
    end
  end
end
