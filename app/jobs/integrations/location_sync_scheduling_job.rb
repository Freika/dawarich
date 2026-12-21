# frozen_string_literal: true

class Integrations::LocationSyncSchedulingJob < ApplicationJob
  queue_as :imports

  def perform
    Integrations::LocationSource::CLIENTS.each_key do |service|
      User.where("settings ->> ? = 'true'", "#{service}_enabled").in_batches do |users|
        ActiveJob.perform_all_later(users.ids.map { |id| Integrations::LocationSyncJob.new(id, service) })
      end
    end
  end
end
