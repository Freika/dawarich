# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Shared geocoding credentials', type: :request do
  before { sign_in create(:user, admin: true) }

  def clear_matching_key
    patch '/admin/settings', params: {
      section: 'map_matching', instance_settings: { map_matching_api_key: '', map_matching_enabled: 'false' },
      instance_settings_clear: { map_matching_api_key: '1' }
    }
  end

  it 'protects an explicit ChibiGeo host when removing the matching key it uses' do
    ENV['PHOTON_API_HOST'] = 'app.chibigeo.com/v1/photon'
    InstanceSettings::Resolver.set(:map_matching_api_key, 'shared')
    clear_matching_key

    expect(flash[:alert]).to include(I18n.t('admin.settings.update.chibigeo_key_required'))
    expect(Geocoding::Config.for.api_key).to eq('shared')
  end

  it 'allows removing a connection when both the host and key are inherited' do
    InstanceSettings::Resolver.set(:geocoding_use_map_matching, true)
    InstanceSettings::Resolver.set(:map_matching_api_key, 'shared')
    expect(Geocoding::Config.for).to be_enabled
    clear_matching_key

    expect(flash[:alert]).to be_nil
    expect(Geocoding::Config.for).not_to be_enabled
  end

  it 'requires a destination before saving a private key alongside a shared host' do
    InstanceSettings::Resolver.set(:geocoding_use_map_matching, true)
    ENV['MAP_MATCHING_API_KEY'] = 'shared'
    patch '/admin/settings', params: { section: 'photon', instance_settings: {
      photon_api_host: '', photon_api_key: 'private', geocoding_use_map_matching: 'true'
    } }

    expect(flash[:alert]).to eq(I18n.t('admin.settings.update.photon_key_needs_host'))
    expect(Geocoding::Config.for).to have_attributes(host: 'app.chibigeo.com/v1/photon', api_key: 'shared')
    expect(InstanceSetting.exists?(key: 'photon_api_key')).to be(false)
  end

  it 'keeps enabled matching configured when its only ChibiGeo key would disappear' do
    InstanceSettings::Resolver.set_many(photon_api_host: 'app.chibigeo.com/v1/photon', photon_api_key: 'shared',
                                        map_matching_enabled: true, map_matching_provider: 'chibigeo')
    patch '/admin/settings', params: { section: 'photon', instance_settings: { photon_api_host: 'photon:2322' } }

    expect(flash[:alert]).to include(I18n.t('admin.settings.update.map_matching_api_key_required'))
    expect(MapMatching::Provider).to be_enabled
  end
end
