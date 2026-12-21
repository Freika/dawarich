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
      now = Time.current.utc
      boundary = checkpoint_boundary(now.beginning_of_month)
      checkpoint = Rails.cache.read(cache_key)
      checkpoint = nil unless reusable?(checkpoint, boundary)
      from = checkpoint ? checkpoint[:before] : @user.points.minimum(:timestamp)
      return [{}, {}] unless from

      history = checkpoint&.fetch(:history)

      # Monthly revisions let us validate the entire prefix without reading its points.
      if from < boundary.to_i
        history = scan(from, boundary.to_i - 1, history, checkpoint: true)
        Rails.cache.write(cache_key, { before: boundary.to_i, signature: signature(boundary), history: },
                          expires_in: 90.days)
        from = boundary.to_i
      end

      private_facts, public_facts = scan(from, now.to_i, history)
      [private_facts, public_facts || private_facts]
    end

    private

    def cache_key
      "achievements/observations/v1/#{@user.id}"
    end

    def reusable?(checkpoint, boundary)
      return false unless checkpoint && checkpoint[:before] <= boundary.to_i

      before = Time.at(checkpoint[:before]).utc
      checkpoint[:signature] == signature(before)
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
       Points::Revision.for_user(@user.id, end_at: boundary.to_i - 1),
       Tracks::Revision.for_user(@user.id, end_at: boundary.to_i - 1),
       Digest::SHA256.hexdigest(corrections.to_json)]
    end

    def scan(from, through, history, checkpoint: false)
      @maskers.each_with_index.map do |masker, index|
        observer = ObservedTime.new(@user, dataset: @dataset, privacy_zone_masker: masker,
                                    prepare_flights: index.zero?, from:, to: through)
        observer.resume(history.fetch(index)) if history
        facts = observer.call
        checkpoint ? observer.checkpoint(facts) : facts
      end
    end
  end
end
