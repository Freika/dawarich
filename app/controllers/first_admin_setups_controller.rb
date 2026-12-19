# frozen_string_literal: true

# Registers the first administrator of a fresh self-hosted instance. Closed as
# soon as any user exists, and never available on Dawarich Cloud.
class FirstAdminSetupsController < ApplicationController
  include SignupLocalePersistable

  LOCK_KEY = Zlib.crc32('dawarich:first_admin_setup')

  before_action :ensure_pending

  def self.pending?
    DawarichSettings.self_hosted? && !User.setup_complete?
  end

  def new
    @user = User.new
  end

  def create
    @user = User.transaction do
      # Two visitors submitting at once must not both become admin.
      User.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK_KEY})")
      next if User.setup_complete?

      admin = User.create(user_params.merge(admin: true))
      User.mark_setup_complete! if admin.persisted?
      admin
    end

    return redirect_to(new_user_session_path) unless @user

    if @user.persisted?
      Rails.logger.info("First admin set up: user #{@user.id} from #{request.remote_ip}")
      persist_signup_locale(@user)
      sign_in(@user)
      redirect_to after_sign_in_path_for(@user)
    else
      @user.password = @user.password_confirmation = nil
      render :new, status: :unprocessable_content
    end
  end

  private

  def ensure_pending
    redirect_to new_user_session_path unless self.class.pending?
  end

  def user_params
    params.require(:user).permit(:email, :password, :password_confirmation)
  end
end
