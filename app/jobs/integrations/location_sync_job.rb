# frozen_string_literal: true

class Integrations::LocationSyncJob < ApplicationJob
  queue_as :imports
  sidekiq_options retry: false

  retry_on StandardError, wait: :polynomially_longer, attempts: 3 do |job, _error|
    job.mark_failed
  end

  def self.start_history(user, service, start_date: nil)
    id = SecureRandom.uuid
    changes = { "#{service}_history_id" => id, "#{service}_history_status" => 'running' }
    if service == 'reitti'
      date = Date.iso8601(start_date.to_s)
      return unless date.between?(Date.new(1970), Time.current.utc.to_date)

      changes['reitti_history_start'] = date.iso8601
    end
    user.with_lock do
      return unless Integrations::LocationSource.new(service, user.settings_hash).configured?

      user.update!(settings: user.settings_hash.merge(changes))
    end
    perform_later(user.id, service, id)
  rescue Date::Error
    nil
  end

  def perform(user_id, service, history_id = nil, months = nil)
    @history_id = history_id
    locked = ActiveRecord::Base.with_advisory_lock("location-sync:#{user_id}", timeout_seconds: 0) do
      user = find_user_or_skip(user_id) || return
      return unless eligible?(user, service)

      recovering = exception_executions.present?
      @sync = Integrations::LocationSync.new(user, service, recovering:)
      if !recovering && !user.entitlements.unlimited_points? &&
         user.points_count.to_i >= user.entitlements.points_limit
        mark_failed('limit')
      elsif history_id
        @sync.history(months)
      else
        @sync.recent
      end
      true
    end
    retry_job(wait: 30.seconds) if !locked && (history_id || executions < 3)
  end

  def mark_failed(status = 'failed')
    if @history_id
      @sync&.save('history_status' => status, 'history_id' => nil)
    else
      @sync&.save('sync_status' => status)
    end
  end

  private

  def eligible?(user, service)
    return false unless user.full_access? && user.in_good_standing?
    return false unless Integrations::LocationSource::CLIENTS.key?(service)
    return false unless Integrations::LocationSource.new(service, user.settings_hash).configured?

    settings = user.settings_hash
    @history_id ? settings["#{service}_history_id"] == @history_id : settings["#{service}_enabled"]
  end
end
