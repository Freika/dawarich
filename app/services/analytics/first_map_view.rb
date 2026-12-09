# frozen_string_literal: true

module Analytics
  # Records first_map_data_viewed once per upload: the first time the map
  # loads a period that holds points of an upload whose outcome was
  # import_succeeded. The browser sends the Rybbit event itself for each
  # recorded upload, so it joins the session that viewed the map; the upload
  # token links it to the upload's other steps.
  #
  # ponytail: "the loaded period holds the upload's points" stands in for "one
  # of its points was drawn in the viewport"; it does not check the viewport,
  # layer visibility or privacy zones. Flag the points in the vector tiles if
  # that difference ever matters.
  class FirstMapView
    # An upload not seen on the map within this window stops being waited for,
    # so the map page does not check every period forever.
    WINDOW = 30.days

    def self.pending_upload_ids(user)
      return [] unless user.analytics_tracked?

      viewed = AnalyticsEvent.event_first_map_data_viewed.where(user_id: user.id).select(:upload_id)
      AnalyticsEvent.event_import_succeeded
                    .where(user_id: user.id, created_at: WINDOW.ago..)
                    .where.not(upload_id: nil)
                    .where.not(upload_id: viewed.where.not(upload_id: nil))
                    .pluck(:upload_id)
    end

    def self.pending?(user)
      pending_upload_ids(user).any?
    end

    # period: a range of Unix timestamps.
    def initialize(user, period)
      @user = user
      @period = period
    end

    # Returns the tokens of the uploads recorded now, and whether any upload
    # is still waiting to be seen.
    def call
      pending = self.class.pending_upload_ids(@user)
      shown = pending.select { |upload_id| shown_in_period?(upload_id) }

      { recorded: shown.filter_map { |upload_id| record(upload_id) }, pending: (pending - shown).any? }
    end

    private

    # Driven by (user_id, timestamp), like the map's own read: `import_id + 0`
    # keeps the planner off index_points_on_import_id, which would walk a
    # large import from end to end when the period holds none of its points.
    def shown_in_period?(upload_id)
      @user.scoped_points
           .where(timestamp: @period)
           .where('points.import_id + 0 IN (?)', Upload.imports(@user.id, upload_id).ids)
           .exists?
    end

    def record(upload_id)
      token = Upload.token(upload_id)
      recorded = AnalyticsEvent.record(user: @user, event: :first_map_data_viewed,
                                       dedup_key: "first_map_data_viewed:upload:#{upload_id}",
                                       upload_id:, properties: { upload_id: token })
      token if recorded
    end
  end
end
