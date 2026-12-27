# frozen_string_literal: true

module EnhancedImport
  class ExtractJob < ApplicationJob
    queue_as :extractions

    # Each requeue rewrites started_at, which is what extraction_stalled? reads,
    # so an unbounded wait would keep the import on "Queued…" forever with
    # nothing in the UI to act on. Give up loudly instead: the card then offers
    # "Retry extraction".
    MAX_LOCK_ATTEMPTS = 60
    LOCK_RETRY_WAIT = 1.minute

    # A deadlock here is transient — the extractor and track generation contend
    # for the same rows. Retry silently rather than red-carding an import the
    # user cannot act on; only surface it once the retries are spent.
    retry_on ActiveRecord::Deadlocked, wait: :polynomially_longer, attempts: 3 do |job, error|
      job.fail_after_deadlock_retries(error)
    end

    def fail_after_deadlock_retries(error)
      import = Import.find_by(id: arguments.first)
      return if import.nil?

      mark_failed!(import, error)
      ExceptionReporter.call(error)
    end

    def perform(import_id, attempt: 1)
      import = Import.find_by(id: import_id)
      return if import.nil?

      return unless EnhancedImport::Translator.supported?(import.source)

      run(import, attempt)
    rescue ActiveRecord::RecordNotFound => e
      ExceptionReporter.call(e)
    end

    private

    # Serialise extractions and track maintenance for the same user.
    def run(import, attempt)
      mark_running!(import)

      counts = Tracks::PerUserLock.with_user_lock(import.user_id) do
        process_stream(import)
      end

      mark_completed!(import, counts)
    rescue Tracks::PerUserLock::AcquisitionTimeout => e
      # Sibling imports from one archive all finish together; wait our turn
      # rather than surfacing a red card the user can do nothing about.
      requeue(import, attempt, e)
    rescue Oj::ParseError, JSON::ParserError => e
      # A bad file is the user's to fix, not ours. The parser message can quote
      # the whole document, so it is neither stored nor logged.
      Rails.logger.info("[EnhancedImport::ExtractJob] import #{import.id} is not valid JSON (#{e.class})")
      message = I18n.with_locale(import.user.locale) { I18n.t('jobs.enhanced_import.extract_job.invalid_json') }
      mark_failed!(import, e, message:)
    rescue ActiveRecord::Deadlocked
      raise
    rescue StandardError => e
      mark_failed!(import, e)
      ExceptionReporter.call(e)
      raise
    end

    def requeue(import, attempt, error)
      if attempt >= MAX_LOCK_ATTEMPTS
        Rails.logger.error(
          "[EnhancedImport::ExtractJob] import #{import.id} could not get the user lock after " \
          "#{attempt} attempts; giving up."
        )
        return mark_failed!(import, error)
      end

      import.update_columns(
        additional_data_extraction_status: Import.additional_data_extraction_statuses[:pending],
        additional_data_extraction: import.additional_data_extraction.merge('started_at' => Time.current.iso8601)
      )
      self.class.set(wait: LOCK_RETRY_WAIT).perform_later(import.id, attempt: attempt + 1)
    end

    def process_stream(import)
      counts = Hash.new(0)
      user = import.user
      place_writer = Writers::PlaceWriter.new(user, import, source: place_source_for(import))
      visit_writer = Writers::VisitWriter.new(user, import)
      track_writer = Writers::TrackWriter.new(user, import)
      segment_writer = Writers::SegmentWriter.new

      EnhancedImport::Translator.new(import).translate do |item|
        case item
        when Extracted::Place
          place, = place_writer.upsert(item)
          counts[:places] += 1 if place
        when Extracted::Visit
          place, created = place_writer.upsert(item.place)
          visit, = visit_writer.upsert(item, place)
          counts[:visits] += 1 if visit
          if created && visit && visit.place_id != place.id
            place_writer.discard(place)
          elsif place
            counts[:places] += 1
          end
        when Extracted::Track
          write_track(item, track_writer, segment_writer, counts, trust_source?(import))
        end
      end

      geocode_unnamed_places(user, place_writer)
      counts
    end

    # Replacing a generated classification and writing the source segments
    # must commit together, even if a segment fails validation.
    def write_track(item, track_writer, segment_writer, counts, trust_source)
      Track.transaction do
        source_segments_take_over = trust_source && item.segments.any?
        track, created = track_writer.upsert(
          item,
          skip_segment_detection: source_segments_take_over
        )
        counts[:tracks] += 1 if track
        if track && source_segments_take_over
          item.segments.each do |segment|
            written_segment, = segment_writer.upsert(track, segment)
            counts[:segments] += 1 if written_segment
          end
          track.update_dominant_mode!
          Tracks::MapMatching::Enqueuer.invalidate_if_changed(track) unless created
        end
      end
    end

    def geocode_unnamed_places(user, place_writer)
      return unless Geocoding::Config.for(user).enabled?

      ActiveJob.perform_all_later(
        place_writer.unnamed_place_ids.map { |place_id| ReverseGeocodingJob.new('place', place_id) }
      )
    end

    def place_source_for(import)
      import.gpx? ? :gpx_waypoint : :photon
    end

    def trust_source?(import)
      import.additional_data_extraction.fetch('options', {}).fetch('trust_source', true)
    end

    def broadcast_card(import)
      Turbo::StreamsChannel.broadcast_replace_to(
        "import_#{import.id}_extraction",
        target: "import-#{import.id}-extraction",
        partial: 'imports/extraction_card',
        locals: { import: import.reload }
      )
    rescue StandardError => e
      Rails.logger.warn("[EnhancedImport::ExtractJob] card broadcast failed import_id=#{import.id}: #{e.message}")
    end

    def mark_running!(import)
      payload = import.additional_data_extraction.merge(
        'started_at' => Time.current.iso8601,
        'completed_at' => nil,
        'error_message' => nil
      )
      import.update_columns(
        additional_data_extraction_status: Import.additional_data_extraction_statuses[:running],
        additional_data_extraction: payload
      )
      broadcast_card(import)
    end

    def mark_completed!(import, counts)
      payload = import.additional_data_extraction.merge(
        'completed_at' => Time.current.iso8601,
        'counts' => counts.transform_keys(&:to_s),
        'error_message' => nil
      )
      finish_extraction(import, :completed, payload)
    end

    def finish_extraction(import, status, payload)
      generate_tracks = payload.delete('generate_tracks')
      import.update_columns(
        additional_data_extraction_status: Import.additional_data_extraction_statuses[status],
        additional_data_extraction: payload
      )
      broadcast_card(import)
      Imports::Create.new(import.user, import).schedule_track_generation if generate_tracks
    end

    def mark_failed!(import, error, message: error.message)
      payload = import.additional_data_extraction.merge(
        'completed_at' => Time.current.iso8601,
        'error_message' => message
      )
      finish_extraction(import, :failed, payload)
    end
  end
end
