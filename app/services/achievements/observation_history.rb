# frozen_string_literal: true

module Achievements
  # Called inside SourceSnapshot. A revision and the evidence it describes must
  # come from the same database snapshot, including during a concurrent import.
  class ObservationHistory
    def initialize(user, dataset:, masker:, privacy_fingerprint:)
      @user = user
      @dataset = dataset
      @privacy_fingerprint = privacy_fingerprint
      @maskers = [Maps::PrivacyZoneMasker.none]
      @maskers << masker if masker.any?
    end

    def call
      @pending_checkpoint = nil
      now = Time.current.utc
      boundary = checkpoint_boundary(now.beginning_of_month)
      checkpoint = Rails.cache.read(cache_key)
      checkpoint = nil unless reusable?(checkpoint, boundary)
      from = checkpoint ? checkpoint[:before] : @user.points.minimum(:timestamp)
      return [{}, {}] unless from

      history = checkpoint&.fetch(:history)

      if from < boundary.to_i
        history = scan(from, boundary.to_i - 1, history, checkpoint: true)
        inputs = checkpoint ? checkpoint[:inputs].dup : {}
        inputs.merge!(fingerprints(from...boundary.to_i))
        @pending_checkpoint = { before: boundary.to_i, signature: signature(boundary), history:,
                                revisions: revisions(boundary), inputs: }
        from = boundary.to_i
      end

      private_facts, public_facts = scan(from, now.to_i, history)
      [private_facts, public_facts || private_facts]
    end

    def save_checkpoint
      Rails.cache.write(cache_key, @pending_checkpoint, expires_in: 90.days) if @pending_checkpoint
    end

    private

    def cache_key
      Cache::UserKeys.achievement_observations(@user.id)
    end

    def reusable?(checkpoint, boundary)
      return false unless checkpoint && checkpoint[:before] <= boundary.to_i

      before = Time.at(checkpoint[:before]).utc
      return false unless checkpoint[:signature] == signature(before)

      current = revisions(before)
      previous = checkpoint.fetch(:revisions)
      return true if previous == current

      months = (previous.keys | current.keys).reject { |month| previous[month] == current[month] }
      ranges = months.map { |month| month.to_time(:utc).to_i...month.next_month.to_time(:utc).to_i }
      return false unless checkpoint[:inputs].slice(*months) == fingerprints(ranges)

      @pending_checkpoint = checkpoint.merge(revisions: current)
      true
    end

    def revisions(boundary)
      Points::Revision.where(user_id: @user.id, month: ...boundary.to_date).pluck(:month, :revision).to_h
    end

    def fingerprints(timestamps)
      altitude = Point.altitude_decimal_supported? ? 'COALESCE(altitude_decimal, altitude)' : 'altitude'
      month = Arel.sql("date_trunc('month', to_timestamp(timestamp) AT TIME ZONE 'UTC')::date")
      checksum = Arel.sql(<<~SQL.squish)
        SUM(hashtextextended(ROW(id, timestamp, lonlat, anomaly, tracker_id, source_id,
          track_id, accuracy, velocity, #{altitude}, motion_data)::text, 0))::text
      SQL
      @user.points.where(timestamp: timestamps).group(month).pluck(month, checksum).to_h
    end

    # Never split a track whose later points can change earlier flight evidence.
    def checkpoint_boundary(boundary)
      loop do
        start = @user.tracks.where('start_at < ? AND end_at >= ?', boundary, boundary).minimum(:start_at)
        return boundary unless start

        boundary = start.utc.beginning_of_month
      end
    end

    def signature(boundary)
      # Manual corrections can change without touching the parent track.
      corrections = TrackSegment.manually_corrected.joins(:track)
                                .where(tracks: { user_id: @user.id, start_at: ...boundary })
                                .order(:id).pluck(:id, :track_id, :start_at, :end_at, :transportation_mode)
      [@dataset&.id, LocationTimezone.version, @privacy_fingerprint,
       Tracks::Revision.for_user(@user.id, end_at: boundary.to_i - 1),
       Digest::SHA256.hexdigest(corrections.to_json)]
    end

    def scan(from, through, history, checkpoint: false)
      @maskers.each_with_index.map do |masker, index|
        observer = ObservedTime.new(@user, dataset: @dataset, privacy_zone_masker: masker,
                                    prepare_flights: index.zero?, from:, to: through)
        observer.resume(history.fetch(index).deep_dup) if history
        facts = observer.call
        checkpoint ? observer.checkpoint(facts) : facts
      end
    end
  end
end
