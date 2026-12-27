# frozen_string_literal: true

class Note < ApplicationRecord
  include Nearable

  ATTACHABLE_ASSOCIATIONS = { 'Trip' => :trips, 'Area' => :areas, 'Visit' => :visits, 'Place' => :places }.freeze
  ALLOWED_ATTACHABLE_TYPES = ATTACHABLE_ASSOCIATIONS.keys.freeze

  MAX_BODY_LENGTH = 10_000

  belongs_to :user
  belongs_to :attachable, polymorphic: true, optional: true

  validates :body, presence: true, length: { maximum: MAX_BODY_LENGTH }

  before_validation :build_lonlat_from_coords, if: -> { @latitude.present? && @longitude.present? }

  validates :noted_at, presence: true
  validates :attachable_type, inclusion: { in: ALLOWED_ATTACHABLE_TYPES }, allow_nil: true
  validate :validate_attachment

  after_save -> { Trip.mark_touched_by_user(attachable_id) }, if: :attached_to_trip_now?

  scope :standalone, -> { where(attachable_id: nil) }
  scope :attached, -> { where.not(attachable_id: nil) }
  scope :for_trip_day, ->(trip, date) { where(attachable: trip).where('CAST(noted_at AS date) = ?', date) }
  scope :for_date, ->(date) { where('CAST(noted_at AS date) = ?', date) }
  scope :in_date_range, ->(start_at, end_at) { where(noted_at: start_at..end_at) }
  scope :within_bounds, lambda { |min_lon, min_lat, max_lon, max_lat|
    where('notes.lonlat && ST_MakeEnvelope(?, ?, ?, ?, 4326)::geography',
          min_lon.to_f, min_lat.to_f, max_lon.to_f, max_lat.to_f)
  }
  # ponytail: substring match with a sequential scan over one user's notes and
  # no stemming. Move to a tsvector column with a GIN index when a user has
  # enough notes for this to be slow, or asks for word-form matching.
  scope :matching, ->(query) { where('notes.body ILIKE ?', "%#{sanitize_sql_like(query.to_s)}%") }
  # Notes about the same month and day as `date`, in earlier years, by the
  # calendar of `timezone`.
  scope :on_this_day_before, lambda { |date, timezone|
    local = "(notes.noted_at AT TIME ZONE 'UTC' AT TIME ZONE #{connection.quote(timezone)})"
    where("EXTRACT(MONTH FROM #{local}) = ? AND EXTRACT(DAY FROM #{local}) = ? AND EXTRACT(YEAR FROM #{local}) < ?",
          date.month, date.day, date.year)
  }
  scope :ordered, -> { order(noted_at: :desc) }
  scope :for_user, ->(user) { where(user: user) }

  def self.body_digest(body)
    Digest::SHA256.hexdigest(body.to_s)
  end

  # Written by a synchronization and not edited since.
  def synced_from_source?
    source_digest.present? && source_digest == self.class.body_digest(body)
  end

  # An attached note is pinned to a calendar day of its attachable and stored at
  # noon UTC. A map note describes a moment, so its day is the user's local day.
  def date
    return noted_at&.utc&.to_date if attachable_id.present? || user.nil?

    noted_at&.in_time_zone(user.safe_settings.timezone)&.to_date
  end

  def date=(val)
    return if val.blank?

    self.noted_at = val.to_date.to_datetime.noon
  end

  # Before the first validation a new note only holds the coordinates it was given.
  def latitude
    lonlat&.y || @latitude
  end

  def longitude
    lonlat&.x || @longitude
  end

  def latitude=(val)
    @latitude = val.presence&.to_f
  end

  def longitude=(val)
    @longitude = val.presence&.to_f
  end

  private

  def attached_to_trip_now?
    attachable_type == 'Trip' && (saved_change_to_attachable_id? || saved_change_to_attachable_type?)
  end

  def build_lonlat_from_coords
    self.lonlat = "POINT(#{@longitude} #{@latitude})"
  end

  def validate_attachment
    return if attachable_type.nil? && attachable_id.nil?

    record = owned_attachable
    return errors.add(:attachable, I18n.t('models.note.must_belong_to_the_same_user')) unless record
    return if noted_at.blank?

    unique_date_per_attachable
    date_within_trip_range(record) if record.is_a?(Trip)
  end

  def owned_attachable
    association = ATTACHABLE_ASSOCIATIONS[attachable_type]
    return unless user && association && attachable_id

    columns = attachable_type == 'Trip' ? %i[id started_at ended_at] : [:id]
    user.public_send(association).select(*columns).find_by(id: attachable_id)
  end

  def unique_date_per_attachable
    scope = user.notes.where(attachable_type: attachable_type, attachable_id: attachable_id).for_date(date)
    scope = scope.where.not(id: id) if persisted?

    errors.add(:date, I18n.t('models.note.has_already_been_taken')) if scope.exists?
  end

  def date_within_trip_range(trip)
    return if trip.started_at.blank? || trip.ended_at.blank?
    return unless date < trip.started_at.to_date || date > trip.ended_at.to_date

    errors.add(:date, I18n.t('models.note.must_be_within_the_trip_date_range'))
  end
end
