# frozen_string_literal: true

# Devise screens whose only job is to send an email (password reset, unlock
# instructions) are closed while the instance has no SMTP, so they never promise
# an email that cannot arrive.
module RequiresEmailDelivery
  extend ActiveSupport::Concern

  private

  def require_email_delivery!
    return if DawarichSettings.email_configured?

    redirect_to new_user_session_path, alert: I18n.t('devise.email_not_configured')
  end
end
