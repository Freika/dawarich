# frozen_string_literal: true

class Users::Digests::Yearly::WrappedNudgeUserJob < ApplicationJob
  queue_as :digests

  def perform(user_id)
    user = find_user_or_skip(user_id) || return
    year = Time.current.year

    return unless user.safe_settings.yearly_digest_emails_enabled?
    return if user.digests.yearly.find_by(year:)&.wrapped_nudged?

    I18n.with_locale(user.locale) do
      digest = calculate_digest(user, year)
      next unless nudgeable?(user, digest)

      notify(user, digest)
      Users::DigestsMailer.with(user:, digest:).wrapped_ready.deliver_later
      digest.mark_wrapped_nudged!
    end
  end

  private

  def calculate_digest(user, year)
    (1..Time.current.month).each do |month|
      Stats::CalculateMonth.new(user.id, year, month, notify_on_failure: false).call
    end

    Users::Digests::CalculateYear.new(user.id, year).call
  end

  def nudgeable?(user, digest)
    digest.present? &&
      !digest.wrapped_nudged? &&
      Users::Digests::Wrapped::Scenes.new(digest, distance_unit: user.safe_settings.distance_unit || 'km').eligible?
  end

  def notify(user, digest)
    path = Rails.application.routes.url_helpers.users_digest_wrapped_path(digest.year)

    Notifications::Create.new(
      user:,
      kind: :info,
      title: I18n.t('wrapped.nudge.title', year: digest.year),
      content: ActionController::Base.helpers.link_to(I18n.t('wrapped.nudge.content'), path),
      deduplicate: true
    ).call
  end
end
