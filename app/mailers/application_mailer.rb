# frozen_string_literal: true

class ApplicationMailer < ActionMailer::Base
  default from: ENV['SMTP_FROM']
  layout 'mailer'

  around_action :use_recipient_locale

  rescue_from ActiveJob::DeserializationError do |exception|
    Rails.logger.info("[ApplicationMailer] discarding delivery for a missing record: #{exception.message}")
  end

  private

  def use_recipient_locale(&action)
    with_user_locale(params&.[](:user), &action)
  end

  def subscription_upgrade_url(user, utm_campaign:, utm_content: 'upgrade')
    "#{MANAGER_URL}/auth/dawarich?token=#{user.generate_subscription_token}" \
      "&utm_source=email&utm_medium=email&utm_campaign=#{utm_campaign}&utm_content=#{utm_content}"
  end

  def with_user_locale(user, &action)
    I18n.with_locale(user&.preferred_locale || I18n.locale) do
      Users::DateTimePreferences.with(user, &action)
    end
  end
end
