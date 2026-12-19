# frozen_string_literal: true

class Integrations::LocationSync
  def initialize(user, service, recovering: false)
    @user = user
    @service = service
    @settings = user.settings_hash
    @client = Integrations::LocationSource::CLIENTS.fetch(service).new(@settings)
    @import = Integrations::PointImport.new(user, recovering:)
  end

  def recent
    cutoff = Time.current.to_i
    from = @settings["#{@service}_sync_from"] || 10.minutes.ago.to_i
    # GeoPulse and Reitti filter by fix time. Recorder filters by receipt time.
    from -= 1.hour.to_i if @service != 'owntracks_recorder' && @settings["#{@service}_last_synced_at"]
    import_range(from, cutoff, live: true)
    return save('sync_status' => 'limit') if @import.quota_truncated

    save('sync_status' => 'ok', 'last_synced_at' => Time.at(cutoff).utc.iso8601, 'sync_from' => cutoff)
  end

  def history(months)
    months ||= @client.months
    if months.any?
      start = Time.utc(*months.first.split('-').map(&:to_i))
      import_range(start.to_i, [start.next_month.beginning_of_month.to_i, Time.current.to_i].min)
    end

    if @import.quota_truncated
      save('history_status' => 'limit', 'history_id' => nil)
    elsif months.size <= 1
      save('history_status' => 'ok', 'history_id' => nil)
    elsif current_source(history: true).exists?
      id = @settings["#{@service}_history_id"]
      Integrations::LocationSyncJob.perform_later(@user.id, @service, id, months.drop(1))
    end
  end

  def save(changes)
    attributes = changes.transform_keys { |key| "#{@service}_#{key}" }
    current_source(history: changes.key?('history_status'))
      .update_all(['settings = settings || ?::jsonb, updated_at = ?', attributes.to_json, Time.current])
  end

  private

  # A disconnect, source edit or history restart may land during the HTTP request.
  def current_source(history:)
    expected = @settings.slice("#{@service}_source_id", "#{@service}_url")
    expected["#{@service}_device"] = @settings["#{@service}_device"] if @settings.key?("#{@service}_device")
    if history
      expected["#{@service}_history_id"] = @settings["#{@service}_history_id"]
    else
      expected["#{@service}_enabled"] = true
    end
    User.where(id: @user.id).where('settings @> ?::jsonb', expected.to_json)
  end

  def import_range(from, to, live: false)
    live_since = 15.minutes.ago.to_i
    @client.each_batch(from, to) do |rows|
      break unless current_source(history: !live).exists?

      points = rows.filter_map { |row| @client.point(row) }.sort_by { |payload| payload[:timestamp] }
      points = @import.unseen(points) if live
      recent, older = points.partition { |payload| live && payload[:timestamp] >= live_since }
      @import.add(older) if older.any?
      @import.add(recent, mode: :realtime) if recent.any?
      break if @import.quota_truncated
    end
  ensure
    @import.finish
  end
end
