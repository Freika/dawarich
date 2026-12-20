# frozen_string_literal: true

class OwnTracks::Recorder::Client < Integrations::LocationClient
  PAGE_SIZE = 10_000
  MONTH_FILE = %r{(?:\A|/)(2\d{3}-(?:0[1-9]|1[0-2]))\.rec\z}

  def initialize(settings)
    super(settings.fetch('owntracks_recorder_url'), 'Accept' => 'application/json')
    @source = {
      user: settings.fetch('owntracks_recorder_username'),
      device: settings.fetch('owntracks_recorder_device')
    }
    @topic = "owntracks/#{@source[:user]}/#{@source[:device]}"
    login = settings['owntracks_recorder_auth_username']
    return if login.blank?

    credentials = "#{login}:#{settings['owntracks_recorder_password']}"
    @headers['Authorization'] = "Basic #{Base64.strict_encode64(credentials)}"
  end

  def months
    paths = request('list', 'results')
    paths.map do |path|
      path.to_s[MONTH_FILE, 1] || raise(Error, 'Unexpected Recorder archive name')
    end.uniq.sort
  end

  def point(row)
    return unless row.is_a?(Hash) && row.fetch('_type', 'location') == 'location'

    coords = coordinates(row['lat'], row['lon'], Integer(row['tst'], exception: false))
    return unless coords

    lat, lon, timestamp = coords
    topic = row['topic'].presence || @topic
    OwnTracks::Params.new(row.merge('topic' => topic, 'lat' => lat, 'lon' => lon, 'tst' => timestamp)).call
  end

  # Recorder filters on the log time, which can differ from the phone's tst.
  # Both API bounds are exclusive. Split full windows instead of advancing by
  # a device timestamp and potentially skipping late uploads or tied times.
  def each_batch(from, to, &block)
    return if from >= to

    rows = request('locations', 'data', from: utc(from - 1), to: utc(to), limit: PAGE_SIZE)
    return yield rows if rows.length < PAGE_SIZE
    raise Error, 'Recorder page cannot be subdivided' if to - from <= 1

    middle = (from + to) / 2
    each_batch(from, middle, &block)
    each_batch(middle, to, &block)
  end

  private

  def utc(seconds)
    Time.at(seconds).utc.strftime('%Y-%m-%dT%H:%M:%S')
  end

  def check_connection
    months
    request('locations', 'data', limit: 1)
  end

  def request(endpoint, key, **params)
    body = get("/api/0/#{endpoint}", **@source.merge(params))
    raise Error, 'Invalid Recorder response' unless body.fetch('status', 200) == 200 && body[key].is_a?(Array)

    body[key]
  end
end
