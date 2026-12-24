# frozen_string_literal: true

# Edits Instance settings — values that belong to the deployment rather than to
# a user. A setting the environment pins is shown read-only beside the variable
# holding it and is refused on write, rather than accepted and discarded.
module Admin
  class SettingsController < ApplicationController
    include FlashStreamable

    SECTIONS = {
      'photon' => %i[geocoding_use_map_matching photon_api_host photon_api_key photon_api_use_https
                     photon_api_language],
      'geoapify' => %i[geoapify_api_key],
      'nominatim' => %i[nominatim_api_host nominatim_api_key nominatim_api_use_https],
      'locationiq' => %i[locationiq_api_key],
      'rate_limit' => %i[reverse_geocoding_rps],
      'points' => %i[store_geodata],
      'map_matching' => InstanceSettings::MapMatchingInput::KEYS,
      'imports' => %i[import_max_file_size_mb kml_max_file_size_mb]
    }.freeze

    before_action :authenticate_user!
    before_action :authenticate_self_hosted!
    before_action :ensure_admin!

    def show
      settings = InstanceSettings::Resolver.integrations
      @settings = InstanceSettings::Registry.keys.index_with { |key| settings.for_form(key) }
      @automatic_provider = settings.automatic_provider
      @unreadable_keys = unreadable_secret_keys
      @geocoding = Geocoding::Config.resolved_config
      @legacy_user_geocoding = ServiceSetting.service_geocoding.where(active: true).exists?
      @section = params[:section].presence_in(SECTIONS.keys) || default_section
    end

    def update
      back = admin_settings_path(section: params[:section].presence_in(SECTIONS.keys))
      input = InstanceSettings::AdminInput.new(submitted_values)
      return redirect_to back, alert: input.errors.join(' '), status: :see_other unless input.valid?

      refused = apply_settings(input.values)

      if refused.any?
        redirect_to back, alert: t('admin.settings.update.pinned', variables: refused.join(', ')), status: :see_other
      else
        redirect_to back, notice: t('admin.settings.update.saved'), status: :see_other
      end
    end

    def test_geocoding
      type, message = Geocoding::ProviderTest.call(latitude: params[:latitude], longitude: params[:longitude])

      respond_to do |format|
        format.turbo_stream { render turbo_stream: stream_flash(type == :notice ? :notice : :error, message) }
        format.html { redirect_to admin_settings_path, type => message, status: :see_other }
      end
    end

    def test_map_matching
      type, message = MapMatching::Atlas::ConnectionTest.call

      respond_to do |format|
        format.turbo_stream { render turbo_stream: stream_flash(type == :notice ? :notice : :error, message) }
        format.html do
          redirect_to admin_settings_path(section: 'map_matching'), type => message, status: :see_other
        end
      end
    end

    def backfill_map_matching
      limit = Integer(params[:request_limit].to_s, 10, exception: false)
      user = User.find_by(id: Integer(params[:user_id].to_s, 10, exception: false))
      provider = MapMatching::Provider
      back = admin_settings_path(section: 'map_matching')
      unless user && limit&.between?(1, Tracks::MapMatchingBackfillJob::MAX_REQUESTS) &&
             provider.enabled? && provider.destination == params[:provider] && provider.processing_allowed?(user)
        return redirect_to back, alert: t('.invalid'), status: :see_other
      end

      Tracks::MapMatchingBackfillJob.perform_later(user.id, params[:provider], limit)
      redirect_to back, notice: t('.queued', limit:), status: :see_other
    end

    private

    def default_section
      @geocoding.enabled? ? @geocoding.provider.to_s : SECTIONS.keys.first
    end

    def ensure_admin!
      user_not_authorized unless current_user&.admin?
    end

    # The resolver treats an undecryptable secret as unset, which on its own
    # renders identically to one that was never stored.
    def unreadable_secret_keys
      InstanceSetting.where(key: InstanceSettings::Registry.secret_keys.map(&:to_s))
                     .reject(&:readable_value?)
                     .map { |setting| setting.key.to_sym }
    end

    def submitted_values
      submitted = params.fetch(:instance_settings, {})
      return {} if submitted.blank?

      submitted.to_unsafe_h.each_with_object({}) do |(key, raw), values|
        definition = registry_definition(key)
        next if definition.nil?
        # A secret is never rendered back into the form, so the browser posts an
        # empty string for one the operator did not touch. Treating that as a
        # value would erase every stored key on any save — so blank means
        # "unchanged", and clearing one is an explicit checkbox.
        next if definition.secret? && raw.to_s.strip.empty? && !clearing?(definition)

        values[definition.key] = if definition.key == :map_matching_provider && raw == 'auto'
                                   nil
                                 else
                                   definition.coerce(raw)
                                 end
      end
    end

    # Returns the variables that refused a write, so the operator is told which
    # ones to remove from the environment rather than left wondering.
    def apply_settings(values)
      pinned, writable = values.partition { |key, _| InstanceSettings::Resolver.pinned?(key) }
      InstanceSettings::Resolver.set_many(writable.to_h) if writable.any?
      pinned.map { |key, _| InstanceSettings::Registry.fetch(key).env_var }
    end

    def clearing?(definition)
      params.fetch(:instance_settings_clear, {})[definition.key.to_s].present?
    end

    def registry_definition(key)
      InstanceSettings::Registry.fetch(key)
    rescue KeyError
      nil
    end
  end
end
