# frozen_string_literal: true

class Integrations::LocationSource
  CLIENTS = {
    'owntracks_recorder' => OwnTracks::Recorder::Client,
    'geopulse' => Integrations::GeoPulseClient,
    'reitti' => Integrations::ReittiClient
  }.freeze
  CONNECTION_FIELDS = {
    'owntracks_recorder' => %w[url username device auth_username password],
    'geopulse' => %w[url api_key],
    'reitti' => %w[url api_key device]
  }.to_h { |name, keys| [name, keys.map { |key| "#{name}_#{key}" }] }.freeze

  attr_reader :name

  def initialize(name, stored, draft = {})
    @name = name
    @stored = stored
    @values = stored.slice(*fields).merge(draft.slice(*fields))
    (fields - [secret, key('enabled')]).each { |field| @values[field] = @values[field].to_s.strip }
    @values[key('url')] = self['url'].delete_suffix('/')
    @values[key('enabled')] = ActiveModel::Type::Boolean.new.cast(self['enabled'])
    @values[secret] = draft[secret].presence || retained_secret
    @values[secret] = @values[secret].to_s.strip if name != 'owntracks_recorder'
  end

  def [](field)
    @values[key(field)]
  end

  def configured?
    return false if self['url'].blank?
    return self['username'].present? && self['device'].present? if name == 'owntracks_recorder'

    self['api_key'].present?
  end

  def valid?
    uri = URI.parse(self['url'])
    return false unless configured? && uri.is_a?(URI::HTTP) && uri.host.present?
    return false if uri.userinfo || uri.query || uri.fragment
    return false if name == 'reitti' && self['device'].present? && !self['device'].match?(/\A[1-9]\d*\z/)

    name != 'owntracks_recorder' || self['auth_username'].present? == self['password'].present?
  rescue URI::InvalidURIError
    false
  end

  def current?(settings)
    keys = fields + [key('source_id')]
    @stored.slice(*keys) == settings.slice(*keys)
  end

  def attributes
    return @values unless source_changed?

    @values.merge(key('last_synced_at') => nil, key('sync_from') => 10.minutes.ago.to_i,
                  key('sync_status') => nil, key('history_id') => nil, key('history_status') => nil,
                  key('source_id') => SecureRandom.uuid)
  end

  private

  def key(field)
    "#{name}_#{field}"
  end

  def fields
    CONNECTION_FIELDS.fetch(name) + [key('enabled')]
  end

  def secret
    key(name == 'owntracks_recorder' ? 'password' : 'api_key')
  end

  def retained_secret
    return unless self['url'] == @stored[key('url')]

    return @stored[secret] unless name == 'owntracks_recorder'
    return if self['auth_username'].blank? || self['auth_username'] != @stored[key('auth_username')]

    @stored[secret]
  end

  def source_changed?
    # A new API token can identify an entirely different account or device.
    keys = name == 'owntracks_recorder' ? %w[url username device] : %w[url api_key device]
    keys.any? { |field| self[field] != @stored[key(field)] }
  end
end
