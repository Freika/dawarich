# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin::Settings' do
  let(:admin) { create(:user, admin: true) }
  let(:non_admin) { create(:user) }

  around do |example|
    saved = %w[PHOTON_API_HOST ATLAS_URL VALHALLA_URL MAP_MATCHING_ENABLED].index_with { |key| ENV.fetch(key, nil) }
    ENV['PHOTON_API_HOST'] = nil
    ENV['ATLAS_URL'] = nil
    ENV['VALHALLA_URL'] = nil
    ENV['MAP_MATCHING_ENABLED'] = nil
    InstanceSettings::Resolver.reset!
    example.run
  ensure
    saved.each { |key, value| ENV[key] = value }
    InstanceSettings::Resolver.reset!
  end

  describe 'authorisation' do
    it 'does not serve the page to a non-admin' do
      sign_in non_admin

      get '/admin/settings'

      expect(response).not_to have_http_status(:ok)
    end

    it 'serves the page to an admin' do
      sign_in admin

      get '/admin/settings'

      expect(response).to have_http_status(:ok)
    end

    it 'refuses a settings write from a non-admin' do
      sign_in non_admin

      patch '/admin/settings', params: { instance_settings: { photon_api_host: 'attempt.example.com' } }

      expect(InstanceSetting.find_by(key: 'photon_api_host')).to be_nil
    end

    it 'does not serve the page on a cloud instance, even to an admin' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      sign_in admin

      get '/admin/settings'

      expect(response).not_to have_http_status(:ok)
    end
  end

  describe 'Cloud configuration access' do
    before do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      sign_in admin
    end

    %w[photon map_matching].each do |section|
      it "blocks direct access to the #{section} settings" do
        get '/admin/settings', params: { section: section }

        expect(response).to have_http_status(:see_other)
        expect(response.body).not_to include('instance_settings[')
      end
    end

    it 'refuses geocoding and matching writes even from a Cloud admin' do
      InstanceSetting.create!(key: 'photon_api_host', value: 'saved.example.com')
      InstanceSetting.create!(key: 'map_matching_enabled', value: false)

      patch '/admin/settings', params: {
        instance_settings: { photon_api_host: 'changed.example.com', map_matching_enabled: 'true',
                             map_matching_api_key: 'attempted-key' }
      }

      expect(response).to have_http_status(:see_other)
      expect(InstanceSetting.find_by!(key: 'photon_api_host').value).to eq('saved.example.com')
      expect(InstanceSetting.find_by!(key: 'map_matching_enabled').value).to be(false)
      expect(InstanceSetting.find_by(key: 'map_matching_api_key')).to be_nil
    end

    %w[test_geocoding test_map_matching].each do |action|
      it "blocks the #{action} action on Cloud" do
        post "/admin/settings/#{action}"

        expect(response).to have_http_status(:see_other)
      end
    end
  end

  describe 'GET show' do
    before { sign_in admin }

    it 'renders a pinned setting as disabled and names the variable pinning it' do
      ENV['PHOTON_API_HOST'] = 'pinned.example.com'
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      expect(response.body).to include('PHOTON_API_HOST')
      expect(response.body).to match(/<input[^>]*id="instance_settings_photon_api_host"[^>]*\sdisabled[\s>]/)
    end

    # Differential: proves the assertion above is about pinning, not about every
    # field happening to carry the attribute.
    it 'leaves an unpinned field editable' do
      ENV['PHOTON_API_HOST'] = 'pinned.example.com'
      InstanceSettings::Resolver.reset!

      get '/admin/settings', params: { section: 'nominatim' }

      expect(response.body).to include('id="instance_settings_nominatim_api_host"')
      expect(response.body).not_to match(/<input[^>]*id="instance_settings_nominatim_api_host"[^>]*\sdisabled[\s>]/)
    end

    it 'never renders a stored secret into the page' do
      InstanceSetting.create!(key: 'geoapify_api_key', value: 'super-secret-value')
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      expect(response.body).not_to include('super-secret-value')
    end
  end

  describe 'sections' do
    before { sign_in admin }

    def section_link(name)
      response.body[/<a[^>]*data-testid="instance-settings-section-#{name}"[^>]*>/]
    end

    it 'switches sections inside a frame that advances the URL, keeping the page scroll' do
      get '/admin/settings'

      frame = response.body[%r{<turbo-frame[^>]*id="instance-settings-sections"[^>]*>.*</turbo-frame>}m]
      expect(frame).to be_present
      expect(frame[/<turbo-frame[^>]*>/]).to include('data-turbo-action="advance"')
      expect(frame).to include('data-testid="instance-settings-section-geoapify"')
      expect(frame).to include('data-testid="instance-settings-pane-photon"')
    end

    it 'saves a section with a full page visit so the flash and geocoding status refresh' do
      get '/admin/settings'

      form = response.body[%r{<form[^>]*action="/admin/settings"[^>]*>}]
      expect(form).to include('data-turbo-frame="_top"')
    end

    it 'lists every section in the navigation' do
      get '/admin/settings'

      %w[photon geoapify nominatim locationiq rate_limit points imports map_matching].each do |name|
        expect(section_link(name)).to be_present, "missing #{name} in the section navigation"
      end
    end

    it 'opens the section of the provider in use' do
      InstanceSetting.create!(key: 'geoapify_api_key', value: 'key')
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      expect(section_link('geoapify')).to include('aria-current="page"')
      expect(response.body).to include('id="instance_settings_geoapify_api_key"')
      expect(response.body).not_to include('id="instance_settings_photon_api_host"')
    end

    it 'opens Photon when no provider is configured' do
      get '/admin/settings'

      expect(section_link('photon')).to include('aria-current="page"')
    end

    it 'renders only the fields of the requested section' do
      get '/admin/settings', params: { section: 'points' }

      expect(response.body).to include('id="instance_settings_store_geodata"')
      expect(response.body).not_to include('id="instance_settings_photon_api_host"')
      expect(response.body).not_to include('id="instance_settings_reverse_geocoding_rps"')
    end

    it 'shows map matching as an instance-wide setting with a visual example and privacy disclosure' do
      get '/admin/settings', params: { section: 'map_matching' }

      expect(response.body).to include('id="instance_settings_atlas_url"')
      expect(response.body).to include('id="instance_settings_map_matching_enabled"')
      expect(response.body).to include('data-testid="map-matching-example"')
      expect(response.body).to include('data-controller="map-matching-demo"')
      expect(response.body).to include('data-testid="map-matching-demo-map"')
      expect(response.body).to include('data-testid="map-matching-demo-source"')
      expect(response.body).to include('Berlin · 2.8 km · Valhalla')
      expect(response.body).to include(ERB::Util.html_escape(I18n.t('admin.settings.show.map_matching.provider_privacy')))
    end

    it 'falls back to the default section for an unknown one' do
      get '/admin/settings', params: { section: 'bogus' }

      expect(response).to have_http_status(:ok)
      expect(section_link('photon')).to include('aria-current="page"')
    end

    it 'returns to the section that was saved' do
      patch '/admin/settings', params: { section: 'nominatim',
                                         instance_settings: { nominatim_api_host: 'nominatim.example.com' } }

      expect(response).to redirect_to(admin_settings_path(section: 'nominatim'))
    end

    it 'marks a section whose value the environment pins' do
      ENV['NOMINATIM_API_KEY'] = 'env-key'
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      expect(section_link('nominatim')).to include('data-status="pinned"')
      expect(section_link('geoapify')).not_to include('data-status')
    end

    it 'offers no save button in a section the environment pins entirely' do
      ENV['GEOAPIFY_API_KEY'] = 'env-key'
      InstanceSettings::Resolver.reset!

      get '/admin/settings', params: { section: 'geoapify' }

      pane = response.body[/data-testid="instance-settings-pane-geoapify".*/m]
      expect(pane).not_to include(I18n.t('admin.settings.show.save'))
    end

    it 'keeps the save button in a section with an editable value' do
      get '/admin/settings', params: { section: 'geoapify' }

      pane = response.body[/data-testid="instance-settings-pane-geoapify".*/m]
      expect(pane).to include(I18n.t('admin.settings.show.save'))
    end

    it 'marks a section holding a secret that cannot be decrypted' do
      setting = InstanceSetting.create!(key: 'locationiq_api_key', value: 'token')
      InstanceSetting.connection.execute(
        "UPDATE instance_settings SET encrypted_value = 'not-valid-ciphertext' WHERE id = #{setting.id}"
      )
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      expect(section_link('locationiq')).to include('data-status="attention"')
    end
  end

  describe 'PATCH update' do
    before { sign_in admin }

    it 'persists a setting that no variable pins' do
      patch '/admin/settings', params: { instance_settings: { photon_api_host: 'stored.example.com' } }

      expect(InstanceSetting.find_by(key: 'photon_api_host')&.value).to eq('stored.example.com')
    end

    # A disabled input is a UI affordance, not a control: the server has to
    # refuse the write too, or the panel is back to accepting input it discards.
    it 'refuses to write a pinned setting even when the form posts it' do
      ENV['PHOTON_API_HOST'] = 'pinned.example.com'
      InstanceSettings::Resolver.reset!

      patch '/admin/settings', params: { instance_settings: { photon_api_host: 'attempt.example.com' } }

      expect(InstanceSetting.find_by(key: 'photon_api_host')).to be_nil
    end

    it 'ignores a key the registry does not declare' do
      patch '/admin/settings', params: { instance_settings: { not_a_setting: 'x' } }

      expect(InstanceSetting.find_by(key: 'not_a_setting')).to be_nil
      expect(response).not_to have_http_status(:internal_server_error)
    end

    it 'stores a secret in the encrypted column' do
      patch '/admin/settings', params: { instance_settings: { geoapify_api_key: 'a-key' } }

      raw = InstanceSetting.connection.select_value(
        "SELECT encrypted_value FROM instance_settings WHERE key = 'geoapify_api_key'"
      )
      expect(raw).to be_present
      expect(raw).not_to include('a-key')
    end
  end

  describe 'import limits' do
    before { sign_in admin }

    it 'shows both limits in their own section, with no environment variable to set' do
      get '/admin/settings', params: { section: 'imports' }

      expect(response.body).to include('data-testid="instance-setting-import_max_file_size_mb"')
      expect(response.body).to include('data-testid="instance-setting-kml_max_file_size_mb"')
      expect(response.body).not_to include('MAX_PARSE_BYTES')
    end

    it 'saves the limits in megabytes' do
      patch '/admin/settings', params: { section: 'imports',
                                         instance_settings: { import_max_file_size_mb: '2048',
kml_max_file_size_mb: '128' } }

      expect(InstanceSettings::Resolver.value(:import_max_file_size_mb)).to eq(2048)
      expect(InstanceSettings::Resolver.value(:kml_max_file_size_mb)).to eq(128)
    end

    it 'keeps the default for a limit below 1 MB, which would refuse every import' do
      patch '/admin/settings', params: { section: 'imports', instance_settings: { import_max_file_size_mb: '0' } }

      expect(InstanceSettings::Resolver.value(:import_max_file_size_mb)).to eq(512)
    end
  end

  describe 'geocoding input' do
    before { sign_in admin }

    it 'stores a pasted URL as a bare host' do
      patch '/admin/settings', params: { instance_settings: { photon_api_host: ' https://Photon.Example.com:2322/ ' } }

      expect(InstanceSetting.find_by(key: 'photon_api_host')&.value).to eq('photon.example.com:2322')
    end

    it 'turns HTTPS on for a TLS-only host pasted with its scheme' do
      patch '/admin/settings',
            params: { instance_settings: { photon_api_host: 'https://app.chibigeo.com/v1/photon',
                                           photon_api_key: 'chibi-key', photon_api_use_https: 'false' } }

      config = Geocoding::Config.resolved_config
      expect(config.host).to eq('app.chibigeo.com/v1/photon')
      expect(config.use_https).to be(true)
    end

    it 'shows the language field in the Photon section' do
      get '/admin/settings', params: { section: 'photon' }

      expect(response.body).to include('id="instance_settings_photon_api_language"')
    end

    it 'stores the Photon language as a lowercase code' do
      patch '/admin/settings', params: { instance_settings: { photon_api_language: ' NL ' } }

      expect(InstanceSetting.find_by(key: 'photon_api_language')&.value).to eq('nl')
    end

    it 'accepts the default keyword Photon uses for local names' do
      patch '/admin/settings', params: { instance_settings: { photon_api_language: 'default' } }

      expect(InstanceSetting.find_by(key: 'photon_api_language')&.value).to eq('default')
    end

    it 'refuses a Photon language that is not a two-letter code' do
      patch '/admin/settings', params: { instance_settings: { photon_api_language: 'english' } }

      expect(InstanceSetting.find_by(key: 'photon_api_language')).to be_nil
      expect(flash[:alert]).to eq(I18n.t('admin.settings.update.language_invalid'))
    end

    it 'refuses a host that is not a bare hostname' do
      patch '/admin/settings', params: { instance_settings: { nominatim_api_host: 'nominatim example.com' } }

      expect(InstanceSetting.find_by(key: 'nominatim_api_host')).to be_nil
      expect(flash[:alert]).to eq(I18n.t('admin.settings.update.host_invalid'))
    end

    it 'does not keep a Photon key for the public komoot host' do
      InstanceSetting.create!(key: 'photon_api_key', value: 'meant-for-another-host')
      InstanceSettings::Resolver.reset!

      patch '/admin/settings',
            params: { instance_settings: { photon_api_host: 'photon.komoot.io', photon_api_key: '' } }

      expect(InstanceSettings::Resolver.value(:photon_api_key)).to be_nil
    end

    it 'refuses a ChibiGeo host without an API key' do
      patch '/admin/settings',
            params: { instance_settings: { photon_api_host: 'app.chibigeo.com/v1/photon', photon_api_key: '' } }

      expect(InstanceSetting.find_by(key: 'photon_api_host')).to be_nil
      expect(flash[:alert]).to eq(I18n.t('admin.settings.update.chibigeo_key_required'))
    end

    it 'accepts a ChibiGeo host with an API key' do
      patch '/admin/settings',
            params: { instance_settings: { photon_api_host: 'app.chibigeo.com/v1/photon',
                                           photon_api_key: 'chibi-key' } }

      expect(InstanceSettings::Resolver.value(:photon_api_host)).to eq('app.chibigeo.com/v1/photon')
      expect(InstanceSettings::Resolver.value(:photon_api_key)).to eq('chibi-key')
    end

    it 'links the ChibiGeo guide for self-hosted geocoding' do
      get '/admin/settings', params: { section: 'photon' }

      expect(response.body).to include('https://chibigeo.com/docs/guides/dawarich-self-hosted-geocoding?')
    end
  end

  describe 'map matching input' do
    before { sign_in admin }

    it 'displays the inherited key without exposing or storing it, including after an automatic save' do
      configure_instance_geocoding(photon_api_host: 'app.chibigeo.com/v1/photon', photon_api_key: 'geo-only-secret')
      get '/admin/settings', params: { section: 'map_matching' }
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('#instance_settings_map_matching_provider option[selected]').text).to include('ChibiGeo')
      expect(page.at_css('#instance_settings_map_matching_api_key')['placeholder']).to include('Photon')
      expect(page.at_css('#instance_settings_map_matching_api_key_clear')).to be_nil
      expect(response.body).not_to include('geo-only-secret')

      patch '/admin/settings', params: { section: 'map_matching', instance_settings: {
        map_matching_provider: 'auto', map_matching_api_key: '', atlas_url: '', map_matching_enabled: 'true'
      } }
      expect(MapMatching::Provider).to be_enabled
      expect(MapMatching::Provider.name).to eq('chibigeo')
      expect(InstanceSetting.exists?(key: 'map_matching_api_key')).to be(false)
      expect(InstanceSetting.find_by(key: 'map_matching_provider')&.value).to be_nil
    end

    it 'keeps matching on ChibiGeo when an admin configures an independent Photon server' do
      patch '/admin/settings', params: { section: 'map_matching', instance_settings: {
        map_matching_provider: 'chibigeo', map_matching_api_key: 'matching-only-secret', map_matching_enabled: 'true'
      } }
      expect(Geocoding::Config.for).not_to be_enabled
      patch '/admin/settings', params: { section: 'photon', instance_settings: { geocoding_use_map_matching: 'true' } }
      expect(Geocoding::Config.for).to be_enabled
      get '/admin/settings', params: { section: 'photon' }
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('#instance_settings_photon_api_host')['placeholder']).to eq('app.chibigeo.com/v1/photon')
      expect(page.at_css('#instance_settings_photon_api_key')['placeholder']).to include('Map matching')
      expect(response.body).not_to include('matching-only-secret')
      patch '/admin/settings', params: { section: 'photon', instance_settings: {
        photon_api_host: 'photon:2322', photon_api_key: '', photon_api_use_https: 'false'
      } }
      expect(Geocoding::Config.for).to have_attributes(host: 'photon:2322', api_key: nil, use_https: false)
      expect(MapMatching::Provider.name).to eq('chibigeo')
      expect(DawarichSettings.map_matching_api_key).to eq('matching-only-secret')
      expect(MapMatching::Provider).to be_enabled
    end

    it 'lets an admin keep HTTPS on for a private Photon server on the first save' do
      InstanceSettings::Resolver.set(:geocoding_use_map_matching, true)
      ENV['MAP_MATCHING_API_KEY'] = 'matching-key'
      get '/admin/settings', params: { section: 'photon' }
      page = Nokogiri::HTML(response.body)
      toggle = page.at_css('#instance_settings_photon_api_use_https')
      expect(toggle['disabled']).to be_nil
      expect(toggle['checked']).to be_present

      patch '/admin/settings', params: { section: 'photon', instance_settings: {
        photon_api_host: 'secure.test', photon_api_key: 'private-key', photon_api_use_https: toggle['value']
      } }
      expect(Geocoding::Config.for).to have_attributes(host: 'secure.test', api_key: 'private-key', use_https: true)
    end

    it 'honors an explicit HTTPS URL even when replacing an HTTP Atlas connection' do
      InstanceSettings::Resolver.set(:geocoding_use_map_matching, true)
      ENV['ATLAS_URL'] = 'http://atlas.test'
      patch '/admin/settings', params: { section: 'photon', instance_settings: {
        photon_api_host: 'https://secure.test', photon_api_key: 'private-key', photon_api_use_https: 'false'
      } }
      expect(Geocoding::Config.for).to have_attributes(host: 'secure.test', api_key: 'private-key', use_https: true)
    end

    [true, false].each do |pinned_https|
      it "keeps the custom Photon HTTPS flag pinned to #{pinned_https} independently of Atlas" do
        InstanceSettings::Resolver.set(:geocoding_use_map_matching, true)
        ENV['ATLAS_URL'] = pinned_https ? 'http://atlas.test' : 'https://atlas.test'
        ENV['PHOTON_API_USE_HTTPS'] = pinned_https.to_s
        expect(Geocoding::Config.for.use_https).to eq(!pinned_https)
        get '/admin/settings', params: { section: 'photon' }
        toggle = Nokogiri::HTML(response.body).at_css('#instance_settings_photon_api_use_https')
        expect(toggle['disabled']).to be_present
        expect(toggle['checked'].present?).to eq(pinned_https)
        patch '/admin/settings', params: { section: 'photon', instance_settings: {
          photon_api_host: 'private.test', photon_api_use_https: (!pinned_https).to_s
        } }
        expect(InstanceSetting.exists?(key: 'photon_api_use_https')).to be(false)
        expect(Geocoding::Config.for).to have_attributes(host: 'private.test', use_https: pinned_https)
      end
    end

    it 'can opt out of automatic geocoding without disabling the matching service' do
      InstanceSettings::Resolver.set(:geocoding_use_map_matching, true)
      ENV['ATLAS_URL'] = 'http://atlas:4567'
      ENV['MAP_MATCHING_ENABLED'] = 'true'
      patch '/admin/settings', params: { section: 'photon', instance_settings: {
        geocoding_use_map_matching: 'false', photon_api_host: ''
      } }
      expect(Geocoding::Config.for).not_to be_enabled
      expect(MapMatching::Provider).to be_enabled
    end

    it 'lets the admin override an inferred Atlas URL, then restore it by clearing the override' do
      configure_instance_geocoding(photon_api_host: 'atlas:4567/api/v1/photon')
      get '/admin/settings', params: { section: 'map_matching' }
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('#instance_settings_atlas_url')['placeholder']).to eq('http://atlas:4567')
      patch '/admin/settings', params: { instance_settings: { atlas_url: 'https://other.test', map_matching_enabled: 'true' } }
      expect(DawarichSettings.atlas_url).to eq('https://other.test')
      patch '/admin/settings', params: { instance_settings: { atlas_url: '' } }
      expect(DawarichSettings.atlas_url).to eq('http://atlas:4567')
      expect(MapMatching::Provider).to be_enabled
    end

    it 'sends no previously saved ChibiGeo key to a replacement Photon host' do
      configure_instance_geocoding(photon_api_host: 'app.chibigeo.com/v1/photon', photon_api_key: 'old-key')
      patch '/admin/settings', params: { instance_settings: { photon_api_host: 'local:2322', photon_api_key: '' } }
      expect(Geocoding::Config.for).to have_attributes(host: 'local:2322', api_key: nil)
    end

    it 'saves unrelated settings when a pinned matching setup lacks its endpoint' do
      ENV['MAP_MATCHING_ENABLED'] = 'true'
      patch '/admin/settings', params: { section: 'imports', instance_settings: { kml_max_file_size_mb: '48' } }
      expect(InstanceSettings::Resolver.value(:kml_max_file_size_mb)).to eq(48)

      patch '/admin/settings', params: { section: 'map_matching', instance_settings: { atlas_url: '' } }
      expect(flash[:alert]).to include(I18n.t('admin.settings.update.atlas_url_required'))
    end

    it 'selects standalone Valhalla and tests the saved server without Atlas or a key' do
      patch '/admin/settings', params: {
        section: 'map_matching',
        instance_settings: { map_matching_provider: 'valhalla', valhalla_url: 'http://router.test:8002/',
                             map_matching_enabled: 'true' }
      }
      expect(MapMatching::Provider).to be_enabled
      expect(DawarichSettings.valhalla_url).to eq('http://router.test:8002')
      get '/admin/settings', params: { section: 'map_matching' }
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('#instance_settings_map_matching_provider option[selected]').text).to eq('Valhalla')
      expect(page.at_css('#instance_settings_valhalla_url')['value']).to eq('http://router.test:8002')
      stub_host_addresses('router.test', '10.0.0.5')
      stub_request(:get, 'http://router.test:8002/status').to_return(body: { version: '3.6.1' }.to_json)
      post '/admin/settings/test_map_matching'
      expect(flash[:notice]).to include('3.6.1')
    end

    it 'requires a dedicated Valhalla endpoint without credentials' do
      ['', 'https://user:pass@router.test', 'http://router.test?token=hidden'].each do |url|
        patch '/admin/settings', params: {
          instance_settings: { map_matching_provider: 'valhalla', valhalla_url: url,
                               atlas_url: 'http://atlas:4567', map_matching_enabled: 'true' }
        }
        expect(flash[:alert]).to include('Valhalla')
        expect(MapMatching::Provider).not_to be_enabled
      end
    end

    it 'stores a valid Atlas URL and enables map matching' do
      patch '/admin/settings', params: {
        section: 'map_matching',
        instance_settings: { atlas_url: 'http://atlas:4567/', map_matching_enabled: 'true' }
      }

      expect(InstanceSettings::Resolver.value(:atlas_url)).to eq('http://atlas:4567')
      expect(InstanceSettings::Resolver.value(:map_matching_enabled)).to be(true)
    end

    it 'stores an encrypted ChibiGeo key, keeps it on blank save and never echoes it in the form' do
      patch '/admin/settings', params: {
        section: 'map_matching', instance_settings: { map_matching_provider: 'chibigeo',
          map_matching_api_key: 'private-matching-test-key', atlas_url: '', map_matching_enabled: 'true' }
      }

      expect(InstanceSettings::Resolver.value(:map_matching_provider)).to eq('chibigeo')
      expect(InstanceSettings::Resolver.value(:map_matching_enabled)).to be(true)
      row = InstanceSetting.find_by!(key: 'map_matching_api_key')
      expect(row[:value]).to be_nil
      expect(row.ciphertext_for(:encrypted_value)).not_to include('private-matching-test-key')

      patch '/admin/settings', params: {
        section: 'map_matching', instance_settings: { map_matching_api_key: '' }
      }
      expect(InstanceSettings::Resolver.value(:map_matching_api_key)).to eq('private-matching-test-key')
      get '/admin/settings', params: { section: 'map_matching' }
      expect(response.body).to include('id="instance_settings_map_matching_provider"')
      expect(response.body).to include('type="password"')
      expect(response.body).not_to include('private-matching-test-key')
    end

    it 'submits connection tests through a separate POST form rather than the settings PATCH form' do
      InstanceSetting.create!(key: 'map_matching_provider', value: 'chibigeo')
      InstanceSetting.create!(key: 'map_matching_api_key', value: 'connection-test-key')
      InstanceSettings::Resolver.reset!

      get '/admin/settings', params: { section: 'map_matching' }

      document = Nokogiri::HTML5(response.body)
      button = document.at_css('button[form="map-matching-connection-test"]')
      form = document.at_css('form#map-matching-connection-test')
      expect(button).to be_present
      expect(form['action']).to eq('/admin/settings/test_map_matching')
      expect(form['method']).to eq('post')
      expect(form.ancestors('form')).to be_empty
      expect(form.css('input[name="_method"]')).to be_empty
    end

    it 'does not enable map matching without an Atlas URL' do
      patch '/admin/settings', params: {
        section: 'map_matching',
        instance_settings: { atlas_url: '', map_matching_enabled: 'true' }
      }

      expect(InstanceSettings::Resolver.value(:map_matching_enabled)).to be(false)
      expect(flash[:alert]).to eq(I18n.t('admin.settings.update.atlas_url_required'))
    end

    it 'rejects credentials embedded in the Atlas URL' do
      patch '/admin/settings', params: {
        section: 'map_matching',
        instance_settings: { atlas_url: 'https://user:secret@atlas.example.com' }
      }

      expect(InstanceSetting.find_by(key: 'atlas_url')).to be_nil
      expect(flash[:alert]).to eq(I18n.t('admin.settings.update.atlas_url_invalid'))
    end

    it 'renders environment-pinned settings as disabled' do
      ENV['ATLAS_URL'] = 'https://atlas.example.com'
      ENV['MAP_MATCHING_ENABLED'] = 'true'
      InstanceSettings::Resolver.reset!

      get '/admin/settings', params: { section: 'map_matching' }

      expect(response.body).to match(/<input[^>]*id="instance_settings_atlas_url"[^>]*\sdisabled[\s>]/)
      expect(response.body).to match(/<input[^>]*id="instance_settings_map_matching_enabled"[^>]*\sdisabled[\s>]/)
    end
  end

  describe 'per-user geocoding left behind by an upgrade' do
    before { sign_in admin }

    it 'tells the admin that per-user settings were not carried over' do
      create(:service_setting, :active, user: non_admin)

      get '/admin/settings'

      expect(response.body).to include(ERB::Util.html_escape(I18n.t('admin.settings.show.geocoding.legacy_user_settings')))
    end

    it 'drops the notice once the instance has a provider' do
      create(:service_setting, :active, user: non_admin)
      configure_instance_geocoding

      get '/admin/settings'

      expect(response.body).not_to include(ERB::Util.html_escape(I18n.t('admin.settings.show.geocoding.legacy_user_settings')))
    end
  end

  describe 'review regressions' do
    before { sign_in admin }

    # Secrets are never rendered back, so the browser posts "" for any key the
    # operator did not touch. Treating that as a value erased every stored key
    # on any save — editing the Photon host wiped the Geoapify key.
    it 'keeps a stored secret when the form posts it back empty' do
      InstanceSetting.create!(key: 'geoapify_api_key', value: 'must-survive')
      InstanceSettings::Resolver.reset!

      patch '/admin/settings',
            params: { instance_settings: { geoapify_api_key: '', photon_api_host: 'edited.example.com' } }

      expect(InstanceSetting.find_by(key: 'geoapify_api_key')&.value).to eq('must-survive')
      expect(InstanceSetting.find_by(key: 'photon_api_host')&.value).to eq('edited.example.com')
    end

    it 'clears a stored secret when the operator ticks the clear box' do
      InstanceSetting.create!(key: 'geoapify_api_key', value: 'remove-me')
      InstanceSettings::Resolver.reset!

      patch '/admin/settings',
            params: { instance_settings: { geoapify_api_key: '' },
                      instance_settings_clear: { geoapify_api_key: '1' } }

      expect(InstanceSetting.find_by(key: 'geoapify_api_key')&.value).to be_nil
    end

    it 'offers the clear affordance only for a stored, unpinned secret' do
      InstanceSetting.create!(key: 'geoapify_api_key', value: 'stored')
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      expect(response.body).to include('instance_settings_clear[geoapify_api_key]')
      expect(response.body).not_to include('instance_settings_clear[locationiq_api_key]')
    end

    it 'still clears a secret when the operator explicitly submits a new one' do
      InstanceSetting.create!(key: 'geoapify_api_key', value: 'old-key')
      InstanceSettings::Resolver.reset!

      patch '/admin/settings', params: { instance_settings: { geoapify_api_key: 'new-key' } }

      expect(InstanceSetting.find_by(key: 'geoapify_api_key')&.value).to eq('new-key')
    end

    # A hidden field cannot be disabled, so a pinned boolean posted on every
    # save and the page reported a refusal the operator could not act on.
    it 'does not emit a postable hidden field for a pinned boolean' do
      saved = ENV.fetch('STORE_GEODATA', nil)
      ENV['STORE_GEODATA'] = 'true'
      InstanceSettings::Resolver.reset!

      get '/admin/settings', params: { section: 'points' }

      expect(response.body).not_to match(/name="instance_settings\[store_geodata\]"\s+value="false"/)
    ensure
      ENV['STORE_GEODATA'] = saved
      InstanceSettings::Resolver.reset!
    end
  end

  describe 'without any feature flag' do
    before { sign_in admin }

    it 'saves a setting while Flipper has never heard of instance settings' do
      patch '/admin/settings', params: { instance_settings: { photon_api_host: 'stored.example.com' } }

      expect(InstanceSetting.find_by(key: 'photon_api_host')&.value).to eq('stored.example.com')
    end
  end

  describe 'settings navigation' do
    before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

    it 'puts Instance settings in the settings tabs for an admin, marked current' do
      sign_in admin

      get '/admin/settings'

      expect(response.body).to match(%r{<a(?=[^>]*href="/admin/settings")(?=[^>]*tab-active)[^>]*>})
    end

    it 'offers the Instance tab to an admin on other settings pages' do
      sign_in admin

      get '/settings/general'

      expect(response.body).to include('href="/admin/settings"')
    end

    it 'does not offer the Instance tab to anyone else' do
      sign_in non_admin

      get '/settings/general'

      expect(response.body).not_to include('href="/admin/settings"')
    end
  end

  describe 'geocoding pause' do
    let(:status) { response.body[%r{<div[^>]*data-testid="instance-settings-geocoding-status".*?</form>}m] }

    before do
      configure_instance_geocoding
      sign_in admin
    end

    it 'shows how long lookups stay paused while the provider is over its limit' do
      Geocoding::Cooldown.start(Geocoding::Config.resolved_config)

      get '/admin/settings'

      expect(status).to include(ERB::Util.html_escape(I18n.t('admin.settings.show.geocoding.paused', minutes: 1)))
    end

    it 'says nothing about a pause when lookups are going out' do
      get '/admin/settings'

      expect(status).not_to include(ERB::Util.html_escape(I18n.t('admin.settings.show.geocoding.paused', minutes: 1)))
    end

    it 'points at the public komoot limits while that host is paused' do
      InstanceSetting.find_by!(key: 'photon_api_host').update!(value: 'photon.komoot.io')
      InstanceSettings::Resolver.reset!
      Geocoding::Cooldown.start(Geocoding::Config.resolved_config)

      get '/admin/settings'

      expect(status).to include(ERB::Util.html_escape(I18n.t('admin.settings.show.geocoding.komoot_warning')))
    end

    it 'does not mention komoot while another host is paused' do
      Geocoding::Cooldown.start(Geocoding::Config.resolved_config)

      get '/admin/settings'

      expect(status).not_to include(ERB::Util.html_escape(I18n.t('admin.settings.show.geocoding.komoot_warning')))
    end
  end

  describe 'POST test_geocoding' do
    it 'is refused for a non-admin and makes no lookup' do
      allow(Geocoding::Search).to receive(:with_config)
      sign_in non_admin

      post '/admin/settings/test_geocoding'

      expect(response).not_to have_http_status(:ok)
      expect(Geocoding::Search).not_to have_received(:with_config)
    end

    it 'says geocoding is not configured when no provider resolves' do
      sign_in admin

      post '/admin/settings/test_geocoding'

      expect(flash[:alert]).to eq(I18n.t('admin.settings.test_geocoding.not_configured'))
    end

    it 'reports the place the saved provider answered with' do
      InstanceSetting.create!(key: 'photon_api_host', value: 'stored.example.com')
      InstanceSettings::Resolver.reset!
      use_real_geocoding_lookups
      allow_any_instance_of(Geocoder::Lookup::Base).to receive(:cache).and_return(nil)
      stub_request(:get, %r{stored\.example\.com/reverse}).to_return(
        status: 200, headers: { 'Content-Type' => 'application/json' },
        body: { type: 'FeatureCollection',
                features: [{ type: 'Feature', properties: { city: 'Leipzig', country: 'Germany' },
                             geometry: { type: 'Point', coordinates: [12.3712, 51.3402] } }] }.to_json
      )
      sign_in admin

      post '/admin/settings/test_geocoding'

      expect(flash[:notice]).to eq(I18n.t('admin.settings.test_geocoding.success', place: 'Leipzig, Germany'))
    end

    it 'names a network failure instead of leaking an internal error' do
      InstanceSetting.create!(key: 'photon_api_host', value: 'stored.example.com')
      InstanceSettings::Resolver.reset!
      allow(Geocoding::Search).to receive(:with_config).and_raise(SocketError, 'getaddrinfo failed')
      sign_in admin

      post '/admin/settings/test_geocoding'

      expect(flash[:alert]).to include('SocketError')
    end

    context 'with test coordinates' do
      before do
        configure_instance_geocoding(photon_api_host: 'stored.example.com')
        sign_in admin
      end

      it 'renders labelled, optional inputs within the test form' do
        get '/admin/settings'

        form = Nokogiri::HTML(response.body).at_css('form[data-testid="geocoding-test-form"]')
        expect(form['action']).to eq('/admin/settings/test_geocoding')
        expect(form['method']).to eq('post')
        expect(form.css('input[type="number"]').map { |input| input['placeholder'] }).to eq(%w[51.3402 12.3712])
        expect(form.at_css('button[type="submit"]')['data-disable-with']).to be_nil
        { latitude: [-90, 90], longitude: [-180, 180] }.each do |name, (min, max)|
          input = form.at_css("input[name='#{name}']")
          expect(form.at_css("label[for='#{input['id']}']").text).to be_present
          expect(%w[type min max step].map { |key| input[key] }).to eq(['number', min.to_s, max.to_s, 'any'])
          expect(input['required']).to be_nil
          expect(form.at_css("##{input['aria-describedby']}").text).to include('51.3402, 12.3712')
        end
      end

      it 'uses custom coordinates in the provider HTTP request and redirects for HTML' do
        use_real_geocoding_lookups
        allow_any_instance_of(Geocoder::Lookup::Base).to receive(:cache).and_return(nil)
        lookup = stub_request(:get, %r{stored\.example\.com/reverse})
                 .with(query: hash_including('lat' => '40.7128', 'lon' => '-74.006'))
                 .to_return(status: 200, headers: { 'Content-Type' => 'application/json' }, body: {
                   type: 'FeatureCollection', features: [{ type: 'Feature',
                     properties: { city: 'Test City', country: 'Test Country' },
                     geometry: { type: 'Point', coordinates: [-74.006, 40.7128] } }]
                 }.to_json)

        expect do
          post '/admin/settings/test_geocoding', params: { latitude: '40.7128', longitude: '-74.0060' }
        end.not_to change(InstanceSetting, :count)

        expect(lookup).to have_been_requested.once
        expect(response).to redirect_to(admin_settings_path)
        expect(response).to have_http_status(:see_other)
        message = I18n.t('admin.settings.test_geocoding.success', place: 'Test City, Test Country')
        expect(flash[:notice]).to eq(message)
      end

      it 'returns a success flash stream for Turbo with custom coordinates' do
        result = double(city: 'Test City', country: 'Test Country')
        allow(Geocoding::Search).to receive(:with_config).and_return([result])

        post '/admin/settings/test_geocoding', params: { latitude: '-33.8688', longitude: '151.2093' },
                                               headers: { 'ACCEPT' => 'text/vnd.turbo-stream.html' }

        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq('text/vnd.turbo-stream.html')
        expect(response.body).to include('<turbo-stream', 'Test City, Test Country')
        expect(Geocoding::Search).to have_received(:with_config).with(
          config: anything, query: [-33.8688, 151.2093], limit: 1, max_wait: 5.0
        )
      end

      it 'keeps the default coordinates when both form fields are empty' do
        result = double(city: 'Test City', country: 'Test Country')
        allow(Geocoding::Search).to receive(:with_config).and_return([result])

        post '/admin/settings/test_geocoding', params: { latitude: '', longitude: '' }

        expect(response).to have_http_status(:see_other)
        expect(Geocoding::Search).to have_received(:with_config).with(
          config: anything, query: [51.3402, 12.3712], limit: 1, max_wait: 5.0
        )
      end

      ['text/html', 'text/vnd.turbo-stream.html'].each do |accept|
        [{ latitude: '91', longitude: '0' }, { latitude: '0' }, { longitude: '12' },
         { latitude: 'bad', longitude: '12' }, { latitude: [], longitude: [] }].each do |input|
          it "reports invalid coordinates #{input.inspect} for #{accept} without a lookup" do
            allow(Geocoding::Search).to receive(:with_config)

            post '/admin/settings/test_geocoding', params: input, headers: { 'ACCEPT' => accept }

            error = I18n.t('admin.settings.test_geocoding.invalid_coordinates')
            if accept == 'text/html'
              expect(response).to have_http_status(:see_other)
              expect(response).to redirect_to(admin_settings_path)
              expect(flash[:alert]).to eq(error)
            else
              expect(response).to have_http_status(:ok)
              expect(response.media_type).to eq(accept)
              expect(response.body).to include('<turbo-stream', ERB::Util.html_escape(error))
            end
            expect(Geocoding::Search).not_to have_received(:with_config)
          end
        end
      end
    end
  end

  describe 'POST backfill_map_matching' do
    before { allow(DawarichSettings).to receive_messages(map_matching_enabled?: true, atlas_url: 'http://atlas:4567') }

    it 'queues a bounded history scan only for an admin using the saved provider' do
      sign_in admin
      get '/admin/settings', params: { section: 'map_matching' }
      expect(response.body).to include('action="/admin/settings/backfill_map_matching"')
      expect do
        post '/admin/settings/backfill_map_matching',
             params: { user_id: non_admin.id, request_limit: '12', provider: MapMatching::Provider.destination }
      end.to have_enqueued_job(Tracks::MapMatchingBackfillJob).with(non_admin.id, MapMatching::Provider.destination, 12)
    end

    it 'rejects invalid limits, stale provider forms and non-admin callers' do
      sign_in admin
      expect do
        [0, 1001, '1.9'].each do |limit|
          post '/admin/settings/backfill_map_matching',
               params: { user_id: admin.id, request_limit: limit, provider: MapMatching::Provider.destination }
        end
        post '/admin/settings/backfill_map_matching',
             params: { user_id: admin.id, request_limit: 1, provider: 'valhalla' }
        sign_in non_admin
        post '/admin/settings/backfill_map_matching', params: { user_id: admin.id, request_limit: 1, provider: MapMatching::Provider.destination }
      end.not_to have_enqueued_job(Tracks::MapMatchingBackfillJob)
    end
  end

  describe 'POST test_map_matching' do
    it 'is refused for a non-admin without contacting Atlas' do
      allow(MapMatching::Atlas::ConnectionTest).to receive(:call)
      sign_in non_admin

      post '/admin/settings/test_map_matching'

      expect(response).not_to have_http_status(:ok)
      expect(MapMatching::Atlas::ConnectionTest).not_to have_received(:call)
    end

    it 'returns the operator to map matching settings with the result' do
      allow(MapMatching::Atlas::ConnectionTest).to receive(:call).and_return([:notice, 'Atlas is ready'])
      sign_in admin

      post '/admin/settings/test_map_matching'

      expect(response).to redirect_to(admin_settings_path(section: 'map_matching'))
      expect(flash[:notice]).to eq('Atlas is ready')
    end
  end

  describe 'secrets and the provider in effect' do
    before { sign_in admin }

    it 'says a stored secret cannot be decrypted instead of showing it as unset' do
      setting = InstanceSetting.create!(key: 'geoapify_api_key', value: 'token')
      InstanceSetting.connection.execute(
        InstanceSetting.sanitize_sql_array(
          ['UPDATE instance_settings SET encrypted_value = ? WHERE id = ?', 'not-valid-ciphertext', setting.id]
        )
      )
      InstanceSettings::Resolver.reset!

      get '/admin/settings', params: { section: 'geoapify' }

      expect(response.body).to include(ERB::Util.html_escape(I18n.t('admin.settings.show.unreadable_secret')))
    end

    it 'replaces an undecryptable secret with the value the operator re-enters' do
      setting = InstanceSetting.create!(key: 'geoapify_api_key', value: 'token')
      InstanceSetting.connection.execute(
        InstanceSetting.sanitize_sql_array(
          ['UPDATE instance_settings SET encrypted_value = ? WHERE id = ?', 'not-valid-ciphertext', setting.id]
        )
      )
      InstanceSettings::Resolver.reset!

      patch '/admin/settings', params: { instance_settings: { geoapify_api_key: 'fresh-key' } }

      expect(response).to have_http_status(:see_other)
      expect(InstanceSetting.find_by(key: 'geoapify_api_key').value).to eq('fresh-key')
    end

    it 'names the provider in effect and the variable pinning it, so a stored one it overrides is not a mystery' do
      saved = ENV.fetch('GEOAPIFY_API_KEY', nil)
      ENV['GEOAPIFY_API_KEY'] = 'env-geo-key'
      InstanceSetting.create!(key: 'photon_api_host', value: 'stored.example.com')
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      status = response.body[%r{<div[^>]*data-testid="instance-settings-geocoding-status".*?</form>}m]
      expect(status).to include('Geoapify')
      expect(status).to include(I18n.t('admin.settings.show.pinned_hint', variable: 'GEOAPIFY_API_KEY'))
      expect(response.body).to match(
        /<a(?=[^>]*data-testid="instance-settings-section-geoapify")(?=[^>]*data-status="in_use")[^>]*>/
      )
    ensure
      ENV['GEOAPIFY_API_KEY'] = saved
      InstanceSettings::Resolver.reset!
    end

    it 'says geocoding is off when no provider is configured' do
      get '/admin/settings'

      expect(response.body).to include(ERB::Util.html_escape(I18n.t('admin.settings.show.geocoding.none')))
      expect(response.body).not_to include('/admin/settings/test_geocoding')
    end

    it 'shows HTTPS as on and locked for a Photon host that only answers over TLS' do
      InstanceSetting.create!(key: 'photon_api_host', value: 'photon.komoot.io')
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      toggle = response.body[/<input[^>]*id="instance_settings_photon_api_use_https"[^>]*>/m]
      expect(toggle).to include('checked')
      expect(toggle).to include('disabled')
      expect(response.body).not_to match(/name="instance_settings\[photon_api_use_https\]"\s+value="false"/)
    end

    it 'renders a whole-number rate without a decimal part' do
      InstanceSetting.create!(key: 'reverse_geocoding_rps', value: 5.0)
      InstanceSettings::Resolver.reset!

      get '/admin/settings', params: { section: 'rate_limit' }

      expect(response.body[/<input[^>]*id="instance_settings_reverse_geocoding_rps"[^>]*>/m]).to include('value="5"')
    end

    it 'masks a pinned secret instead of calling it stored here' do
      saved = ENV.fetch('GEOAPIFY_API_KEY', nil)
      ENV['GEOAPIFY_API_KEY'] = 'env-geo-key'
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      field = response.body[/<input[^>]*id="instance_settings_geoapify_api_key"[^>]*>/m]
      expect(field).to include('placeholder="••••••••"')
      expect(field).not_to include('env-geo-key')
    ensure
      ENV['GEOAPIFY_API_KEY'] = saved
      InstanceSettings::Resolver.reset!
    end

    it 'offers to clear a secret that can no longer be decrypted' do
      setting = InstanceSetting.create!(key: 'locationiq_api_key', value: 'token')
      InstanceSetting.connection.execute(
        "UPDATE instance_settings SET encrypted_value = 'not-valid-ciphertext' WHERE id = #{setting.id}"
      )
      InstanceSettings::Resolver.reset!

      get '/admin/settings', params: { section: 'locationiq' }

      expect(response.body).to include('instance_settings_clear[locationiq_api_key]')
    end

    it 'does not claim an unreadable secret when every stored secret decrypts' do
      InstanceSetting.create!(key: 'geoapify_api_key', value: 'token')
      InstanceSettings::Resolver.reset!

      get '/admin/settings'

      expect(response.body).not_to include(ERB::Util.html_escape(I18n.t('admin.settings.show.unreadable_secret')))
    end
  end

  describe 'locale parity' do
    it 'defines the admin settings strings in every shipped locale' do
      en = I18n.t('admin.settings.show.title', locale: :en, default: nil)
      expect(en).to be_present

      keys = %w[admin.settings.show.title settings.navigation.instance
                admin.settings.show.unreadable_secret admin.settings.test_geocoding.success
                admin.settings.show.geocoding.none admin.settings.show.geocoding.chain_hint
                admin.settings.show.providers.photon admin.settings.show.fields.store_geodata_hint
                admin.settings.show.geocoding.legacy_user_settings admin.settings.update.host_invalid
                admin.settings.update.chibigeo_key_required]
      %i[de es fr pl ca].product(keys).each do |locale, key|
        expect(I18n.t(key, locale: locale, default: nil)).to be_present, "missing #{key} for #{locale}"
      end
    end

    it 'defines the coordinate input and validation strings without locale fallbacks' do
      keys = %w[admin.settings.show.geocoding.test_latitude admin.settings.show.geocoding.test_longitude
                admin.settings.show.geocoding.test_coordinates_hint admin.settings.test_geocoding.invalid_coordinates]
      %i[en de es fr pl ca zh].product(keys).each do |locale, key|
        expect(I18n.exists?(key, locale, fallback: false)).to be(true), "missing #{key} for #{locale}"
      end
    end
  end
end
