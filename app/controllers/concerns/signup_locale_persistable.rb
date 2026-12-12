# frozen_string_literal: true

module SignupLocalePersistable
  extend ActiveSupport::Concern

  private

  # Only a language the reader actually picked is worth pinning to the account.
  # Recording the default here would answer `suggested_locale`'s "has the reader
  # chosen?" question for every new account, so someone signing up from a French
  # browser would never be offered French again.
  def persist_signup_locale(resource)
    return if supported_locale(params[:locale]).nil? && session[:locale].blank?

    resource.settings = (resource.settings || {}).merge('locale' => I18n.locale.to_s)
    resource.save!
  end
end
