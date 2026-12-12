# frozen_string_literal: true

class Users::UnlocksController < Devise::UnlocksController
  include RequiresEmailDelivery

  before_action :require_email_delivery!, only: %i[new create]
end
