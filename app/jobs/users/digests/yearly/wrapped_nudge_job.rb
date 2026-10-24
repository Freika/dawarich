# frozen_string_literal: true

class Users::Digests::Yearly::WrappedNudgeJob < ApplicationJob
  queue_as :digests

  BATCH_SIZE = 500

  def perform
    year = Time.current.year

    users = ::User.active_or_trial.where(id: Stat.where(year:).select(:user_id))

    users.find_in_batches(batch_size: BATCH_SIZE) do |batch|
      jobs = batch.select { |user| user.safe_settings.yearly_digest_emails_enabled? }
                  .map { |user| Users::Digests::Yearly::WrappedNudgeUserJob.new(user.id) }

      ActiveJob.perform_all_later(jobs)
    end
  end
end
