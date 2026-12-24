# frozen_string_literal: true

# Registers the flags the code reads and removes flags for features that now ship unconditionally.
module FeatureFlags
  # Flags the code reads. Registering one leaves an existing flag's state untouched,
  # so a new flag starts disabled and an instance that enabled it keeps it on.
  REGISTERED = %i[map_matching_shadow_mode map_matching_sample map_matching_preview].freeze

  # Flags whose feature shipped unconditionally and no longer gates anything.
  RETIRED = %i[posters stay_point_detection instance_settings_resolver achievements poster_ordering].freeze

  def self.apply_defaults!
    REGISTERED.each { |flag| Flipper.add(flag) }
    RETIRED.each { |flag| Flipper.remove(flag) if Flipper.exist?(flag) }
  end
end
