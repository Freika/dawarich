# frozen_string_literal: true

module TimezoneOptionsHelper
  # Options for the timezone select in Settings: Rails' named zones plus every
  # IANA zone a country uses, so zones Rails doesn't name (America/Vancouver,
  # America/Edmonton, Europe/Kyiv, ...) can be chosen. The saved zone is always
  # listed, so submitting the form never replaces it with the first option.
  def timezone_options(selected = nil)
    names = ActiveSupport::TimeZone.all.map { |zone| zone.tzinfo.name }
    names.concat(TZInfo::Timezone.all_country_zone_identifiers)
    names << selected if selected.present?

    names.uniq
         .filter_map { |name| ActiveSupport::TimeZone[name] }
         .uniq { |zone| zone.tzinfo.name }
         .sort_by { |zone| [zone.utc_offset, zone.tzinfo.name] }
         .map { |zone| ["(GMT#{zone.formatted_offset}) #{zone.tzinfo.name}", zone.tzinfo.name] }
  end
end
