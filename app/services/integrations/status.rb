# frozen_string_literal: true

module Integrations
  class Status
    SERVICES = %w[immich photoprism airtrail teslamate trek owntracks_recorder geopulse reitti].freeze

    def self.for(user)
      new(user)
    end

    def initialize(user)
      @user = user
      @status = {}
    end

    def configured?(service)
      service = service.to_s

      case service
      when 'trek'
        user.trip_sources.active.where(provider: 'trek').exists?
      when *Integrations::LocationSource::CLIENTS.keys
        Integrations::LocationSource.new(service, settings).configured?
      when 'teslamate'
        settings['teslamate_url'].present?
      else
        settings["#{service}_url"].present? && settings["#{service}_api_key"].present?
      end
    end

    def status(service)
      service = service.to_s
      return @status[service] if @status.key?(service)

      @status[service] = resolve_status(service)
    end

    private

    attr_reader :user

    def resolve_status(service)
      return unless configured?(service)

      if service == 'trek'
        trek_status
      else
        normalize(settings["#{service}_connection_status"])
      end
    end

    def settings
      @settings ||= user.safe_settings.settings
    end

    def trek_status
      source = user.trip_sources.active.where(provider: 'trek').first ||
               user.trip_sources.where(provider: 'trek').order(updated_at: :desc).first
      return unless source

      source.active? ? :connected : :failed
    end

    def normalize(value)
      case value
      when 'ok' then :connected
      when 'failed' then :failed
      end
    end
  end
end
