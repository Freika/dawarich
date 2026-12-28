# frozen_string_literal: true

# Main orchestrator service for parallel track generation
# Coordinates time chunking, job scheduling, and session management
class Tracks::ParallelGenerator
  include Tracks::Segmentation
  include Tracks::TrackBuilder

  attr_reader :user, :start_at, :end_at, :mode, :chunk_size, :untracked_only, :job_queue

  # job_queue moves the chunk fan-out off :tracks, where it would otherwise
  # compete with Tracks::RealtimeGenerationJob. Housekeeping callers that are
  # rebuilding whole histories pass :low_priority so live tracking stays ahead.
  def initialize(user, start_at: nil, end_at: nil, mode: :bulk, chunk_size: 1.day, untracked_only: false,
                 job_queue: nil, incoming_ids: [])
    @user = user
    @start_at = start_at
    @end_at = end_at
    @mode = mode.to_sym
    @chunk_size = chunk_size
    @untracked_only = untracked_only
    @job_queue = job_queue
    @incoming_ids = incoming_ids
  end

  def call
    Tracks::PerUserLock.with_user_lock(user.id) { clean_existing_tracks } if mode.in?(%i[bulk daily]) && !untracked_only

    reconcile_daily_stops if mode == :daily && untracked_only && start_at && end_at
    time_chunks = generate_time_chunks
    return 0 if time_chunks.empty?

    # Create session for tracking progress
    session = create_generation_session(time_chunks.size)

    # Enqueue chunk processing jobs
    enqueue_chunk_jobs(session.session_id, time_chunks)

    # Enqueue boundary resolver job (with delay to let chunks complete)
    enqueue_boundary_resolver(session.session_id, time_chunks.size)

    Rails.logger.info(
      "Started parallel track generation for user #{user.id} " \
      "with #{time_chunks.size} chunks (session: #{session.session_id})"
    )

    session
  end

  private

  # A stay can become conclusive only after the realtime window has
  # moved on. Split provisional paths once before parallel orphan claims.
  def reconcile_daily_stops
    from = [start_at.to_i, end_at.to_i - Tracks::DailyGenerationJob::RECHECK_WINDOW.to_i].max
    return if from >= end_at.to_i

    Tracks::PerUserLock.with_user_lock(user.id) do
      thresholds = Tracks::StationaryStops.thresholds_for(user)
      ids = Track.stationary_break_point_ids(user.id, from, end_at.to_i, thresholds)
      Tracks::StopReconciler.new(user, from, end_at.to_i).call(ids.to_set)
    end
  end

  def generate_time_chunks
    chunker = Tracks::TimeChunker.new(
      user,
      start_at: start_at,
      end_at: end_at,
      chunk_size: chunk_size
    )

    chunks = chunker.call
    # The daily repair can start inside a stay. Give its first chunk
    # the same lookbehind as an interior chunk without moving the
    # boundary of the range being repaired.
    if mode == :daily && untracked_only && chunks.any?
      first = chunks.first
      first[:buffer_start_timestamp] = first[:start_timestamp] - chunker.buffer_size.to_i
    end
    chunks
  end

  def create_generation_session(total_chunks)
    metadata = {
      mode: mode.to_s,
      incoming_ids: @incoming_ids,
      chunk_size: humanize_duration(chunk_size),
      start_at: start_at&.iso8601,
      end_at: end_at&.iso8601,
      untracked_only: untracked_only,
      user_settings: {
        time_threshold_minutes: time_threshold_minutes,
        distance_threshold_meters: distance_threshold_meters,
        distance_threshold_behavior: 'ignored_for_frontend_parity'
      }
    }

    session_manager = Tracks::SessionManager.create_for_user(user.id, metadata)
    session_manager.mark_started(total_chunks)
    session_manager
  end

  def enqueue_chunk_jobs(session_id, time_chunks)
    time_chunks.each do |chunk|
      enqueue_on(Tracks::TimeChunkProcessorJob).perform_later(
        user.id,
        session_id,
        chunk.merge(untracked_only: untracked_only)
      )
    end
  end

  def enqueue_boundary_resolver(session_id, chunk_count)
    # Delay based on estimated processing time (30 seconds per chunk + buffer)
    estimated_delay = [chunk_count * 30.seconds, 5.minutes].max

    enqueue_on(Tracks::BoundaryResolverJob, wait: estimated_delay).perform_later(
      user.id,
      session_id
    )
  end

  def enqueue_on(job_class, wait: nil)
    options = {}
    options[:wait] = wait if wait
    options[:queue] = job_queue if job_queue

    options.empty? ? job_class : job_class.set(**options)
  end

  def clean_existing_tracks
    if time_range_defined?
      user.tracks.where(
        '(start_at, end_at) OVERLAPS (?, ?)',
        start_at&.in_time_zone,
        end_at&.in_time_zone
      ).destroy_all
    else
      user.tracks.destroy_all
    end
  end

  def time_range_defined?
    start_at.present? || end_at.present?
  end

  def time_range
    return nil unless time_range_defined?

    start_time = start_at&.to_i
    end_time = end_at&.to_i

    if start_time && end_time
      Time.zone.at(start_time)..Time.zone.at(end_time)
    elsif start_time
      Time.zone.at(start_time)..
    elsif end_time
      ..Time.zone.at(end_time)
    end
  end

  def daily_time_range
    day = start_at&.to_date || Date.current
    day.beginning_of_day.to_i..day.end_of_day.to_i
  end

  def distance_threshold_meters
    @distance_threshold_meters ||= user.safe_settings.meters_between_routes.to_i
  end

  def time_threshold_minutes
    @time_threshold_minutes ||= user.safe_settings.minutes_between_routes.to_i
  end

  def humanize_duration(duration)
    seconds = duration.to_i
    unit, count = duration_unit_and_count(seconds)
    "#{count} #{unit}#{'s' if count != 1}"
  end

  def duration_unit_and_count(seconds)
    if seconds >= 86_400 then ['day', seconds / 86_400]
    elsif seconds >= 3600 then ['hour', seconds / 3600]
    elsif seconds >= 60   then ['minute', seconds / 60]
    else ['second', seconds]
    end
  end
end
