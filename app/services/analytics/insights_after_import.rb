# frozen_string_literal: true

module Analytics
  # Records insights_viewed_after_import once per upload: the first opening of
  # Insights after the upload's points were seen on the map. An opening before
  # that does not count. Returns the tokens of the uploads recorded now; the
  # page sends the Rybbit events from the browser, so they join its session.
  class InsightsAfterImport
    def initialize(user)
      @user = user
    end

    def call
      return [] unless @user.analytics_tracked?

      upload_ids_seen_on_map.filter_map { |upload_id| record(upload_id) }
    end

    private

    def upload_ids_seen_on_map
      counted = AnalyticsEvent.event_insights_viewed_after_import.where(user_id: @user.id).select(:upload_id)
      AnalyticsEvent.event_first_map_data_viewed
                    .where(user_id: @user.id)
                    .where.not(upload_id: nil)
                    .where.not(upload_id: counted)
                    .pluck(:upload_id)
    end

    def record(upload_id)
      token = Upload.token(upload_id)
      recorded = AnalyticsEvent.record(user: @user, event: :insights_viewed_after_import,
                                       dedup_key: "insights_viewed_after_import:#{upload_id}",
                                       upload_id:, properties: { upload_id: token })
      token if recorded
    end
  end
end
