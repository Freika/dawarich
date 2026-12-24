# frozen_string_literal: true

class Users::DestroyConfirmationsController < ApplicationController
  before_action :no_store_headers
  before_action :verify_destroy_token
  around_action :use_account_locale
  before_action :ensure_account_deletable

  # Mail scanners and link previews open the emailed link on their own, so GET
  # only asks. Deleting takes a click on the button, which sends a POST.
  def show; end

  def create
    return reject_with(:this_deletion_link_has_already_been_used) unless Users::VerifyDestroyToken.consume!(@jti)

    Users::DestroyJob.perform_later(@user.id) if @user.mark_as_deleted_atomically!

    sign_out(@user) if user_signed_in? && current_user&.id == @user.id

    notice = I18n.t('controllers.users.destroy_confirmations.your_account_has_been_scheduled_for_deletion_we_are_sorry')
    redirect_to new_user_session_path, notice: notice
  end

  private

  def verify_destroy_token
    result = Users::VerifyDestroyToken.new(params[:token]).call
    @user = result.user
    @jti = result.jti
  rescue Users::VerifyDestroyToken::TokenReplayed
    reject_with(:this_deletion_link_has_already_been_used)
  rescue Users::VerifyDestroyToken::InvalidToken
    reject_with(:deletion_link_invalid_or_expired)
  end

  # The email was in the account's language. A signed-out reader who has not
  # picked a language here gets the same one, including on the sign-in page after.
  def use_account_locale(&)
    locale = @user.preferred_locale
    return yield if locale.nil? || user_signed_in? || params[:locale].present? || session[:locale].present?

    session[:locale] = locale.to_s
    I18n.with_locale(locale, &)
  end

  def ensure_account_deletable
    return if @user.can_delete_account?

    reject_with(:cannot_delete_account_while_you_own_a_family_with_other)
  end

  def reject_with(reason)
    redirect_to new_user_session_path, alert: I18n.t(reason, scope: 'controllers.users.destroy_confirmations')
  end

  # No `Referrer-Policy: no-referrer` here: it makes browsers send `Origin: null`
  # with the form, which Rails' CSRF check rejects.
  def no_store_headers
    response.headers['Cache-Control'] = 'no-store'
    response.headers['Pragma'] = 'no-cache'
  end
end
