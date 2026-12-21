# frozen_string_literal: true

class Users::Destroy
  attr_reader :user

  def initialize(user)
    @user = user
  end

  def call
    user_id = user.id

    cancel_scheduled_jobs

    Users::DataLock.with_exclusive(user_id) do
      # delete_all bypasses attachment callbacks, so capture the owners now and
      # purge only after commit: a rolled-back deletion must keep its files.
      attachment_owner_ids = {
        'Import' => user.imports.pluck(:id),
        'Export' => user.exports.pluck(:id),
        'Points::RawDataArchive' => user.raw_data_archives.pluck(:id)
      }

      # Checked before any points go: batches run outside the transaction,
      # so a blocked owner would otherwise lose every point and keep the account.
      ensure_not_blocking_family_owner!
      delete_points_in_batches

      ActiveRecord::Base.transaction do
        # Re-check inside the transaction to prevent a TOCTOU race
        # (a member could join between the first check and the delete).
        created_family = ensure_not_blocking_family_owner!

        # Delete associated records first (dependent: :destroy associations)
        # IMPORTANT: Order matters due to foreign key constraints!

        user.points.delete_all
        user.imports.delete_all
        user.stats.delete_all
        user.exports.delete_all
        user.posters.destroy_all
        user.route_videos.destroy_all
        user.notifications.delete_all
        user.achievement_progresses.delete_all
        user.user_achievements.delete_all
        user.flights.delete_all
        user.notes.delete_all
        user.service_settings.delete_all

        # Delete place_visits BEFORE visits and places
        PlaceVisit.where(visit_id: user.visits.select(:id)).delete_all
        PlaceVisit.where(place_id: user.places.select(:id)).delete_all

        # Delete visits BEFORE areas (visits has FK to areas)
        user.visits.delete_all
        user.areas.delete_all

        Visit.where(place_id: user.places.select(:id)).update_all(place_id: nil)
        user.places.delete_all

        # Delete taggings BEFORE tags (taggings has FK to tags)
        Tagging.where(tag_id: user.tags.select(:id)).delete_all
        user.tags.delete_all

        user.trips.find_each(&:destroy!)
        user.trip_sources.delete_all

        # Delete track_segments and video_exports BEFORE tracks (both have FK to tracks)
        TrackSegment.where(track_id: user.tracks.select(:id)).delete_all
        delete_video_exports_for(user)
        user.tracks.delete_all
        Points::Revision.where(user_id: user.id).delete_all
        Tracks::Revision.where(user_id: user.id).delete_all

        user.raw_data_archives.delete_all
        user.digests.delete_all
        user.sent_family_invitations.delete_all if user.respond_to?(:sent_family_invitations)

        # Delete family location requests (has FK to users via requester_id and target_user_id)
        Family::LocationRequest.where(requester_id: user.id)
                               .or(Family::LocationRequest.where(target_user_id: user.id))
                               .delete_all

        # Delete family associations (memberships before family due to FK)
        # Delete ALL family memberships for this user (using direct query to avoid association cache issues)
        Family::Membership.where(user_id: user.id).delete_all

        # If user created a family, delete all remaining memberships and the family
        # Reuses created_family from the validation check above
        if created_family
          # Delete location requests referencing this family before deleting the family
          Family::LocationRequest.where(family_id: created_family.id).delete_all
          Family::Membership.where(family_id: created_family.id).delete_all
          created_family.delete
        end

        # Hard delete the user (bypasses soft-delete, skips callbacks)
        User.mark_setup_complete! if DawarichSettings.self_hosted?
        user.delete
      end

      attachment_owner_ids.each { |record_type, record_ids| purge_attachments_for(record_type, record_ids) }
    end

    Rails.logger.info "User #{user_id} and all associated data deleted"

    cleanup_user_cache(user_id)
    forget_geofence_state

    true
  end

  private

  # Large accounts hold millions of points; one DELETE for all of them would
  # be a long transaction and a WAL spike that stalls the replica.
  POINT_BATCH_SIZE = 10_000

  def ensure_not_blocking_family_owner!
    created_family = Family.find_by(creator_id: user.id)
    return created_family unless created_family
    return created_family if Family::Membership.where(family_id: created_family.id).count <= 1

    error_message = I18n.t('services.users.destroy.cannot_delete_user_who_owns_a_family_with_other_members')
    Rails.logger.warn "#{error_message}: user_id=#{user.id}"
    user.errors.add(:base, error_message)
    raise ActiveRecord::RecordInvalid, user
  end

  def delete_points_in_batches
    loop do
      ids = Point.where(user_id: user.id).limit(POINT_BATCH_SIZE).pluck(:id)
      break if ids.empty?

      Point.where(id: ids).delete_all
    end
  end

  CANCELLABLE_JOB_CLASSES = %w[
    Users::MailerSendingJob
    Users::Digests::Yearly::EmailSendingJob
    Users::Digests::Monthly::EmailSendingJob
    Users::Digests::EmailSendingJob
    Tracks::RealtimeGenerationJob
    Tracks::BoundaryResolverJob
  ].freeze

  def cancel_scheduled_jobs
    scheduled_set = Sidekiq::ScheduledSet.new

    jobs_cancelled = scheduled_set.select do |job|
      wrapped_class = job.item['wrapped']
      next false unless CANCELLABLE_JOB_CLASSES.include?(wrapped_class)

      # ActiveJob stores arguments in args[0]['arguments'], first argument is user_id
      job.args.first&.dig('arguments')&.first == user.id
    end.map(&:delete).count

    Rails.logger.info "Cancelled #{jobs_cancelled} scheduled jobs for user #{user.id}"
  rescue StandardError => e
    Rails.logger.warn "Failed to cancel scheduled jobs for user #{user.id}: #{e.message}"
    ExceptionReporter.call(e, 'Failed to cancel scheduled jobs during user deletion')
  end

  def purge_attachments_for(record_type, record_ids)
    ActiveStorage::Attachment
      .where(record_type: record_type, record_id: record_ids)
      .find_each(&:purge)
  rescue StandardError => e
    Rails.logger.warn "Failed to purge #{record_type} attachments: #{e.message}"
    ExceptionReporter.call(e, "Failed to purge #{record_type} attachments for user #{user.id}")
  end

  # video_exports table exists (FK to tracks and users) but has no model class.
  # Use raw SQL to avoid NameError.
  def delete_video_exports_for(user)
    return unless ActiveRecord::Base.connection.table_exists?('video_exports')

    ActiveRecord::Base.connection.execute(
      ActiveRecord::Base.sanitize_sql_array(
        ['DELETE FROM video_exports WHERE user_id = ?', user.id]
      )
    )
  end

  def forget_geofence_state
    GeofenceEvents::StateStore.new(user).reset!
  rescue GeofenceEvents::StateStore::Unavailable => e
    Rails.logger.warn "Failed to clear geofence state for user #{user.id}: #{e.message}"
  end

  def cleanup_user_cache(user_id)
    cache_keys = [
      Cache::UserKeys.achievement_observations(user_id),
      Cache::UserKeys.countries_visited(user_id),
      Cache::UserKeys.cities_visited(user_id),
      Cache::UserKeys.years_tracked(user_id),
      Cache::UserKeys.points_geocoded_stats(user_id)
    ]

    cache_keys.each { |key| Rails.cache.delete(key) }

    Rails.logger.info "Cleared cache for user #{user_id}"
  rescue StandardError => e
    Rails.logger.warn "Failed to clear cache for user #{user_id}: #{e.message}"
  end
end
