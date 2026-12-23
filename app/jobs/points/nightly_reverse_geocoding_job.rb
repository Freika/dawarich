# frozen_string_literal: true

# Keep the existing cron entry and any already queued nightly runs.
class Points::NightlyReverseGeocodingJob < Points::BackfillReverseGeocodingJob
end
