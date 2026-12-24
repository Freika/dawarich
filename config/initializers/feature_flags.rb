# frozen_string_literal: true

# Remove retired feature flags on both fresh installs and upgrades. Rescued so
# boot never fails when the Flipper tables aren't present yet (e.g. during
# `db:migrate` on a brand-new database).
Rails.application.config.after_initialize do
  # Tests exercise registration explicitly; Swagger dry runs must not commit rows.
  next if Rails.env.test?

  FeatureFlags.apply_defaults!
rescue StandardError => e
  Rails.logger.warn("[feature_flags] could not register flags: #{e.class}: #{e.message}")
end
