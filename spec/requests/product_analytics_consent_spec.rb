# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Product analytics consent', type: :request do
  let(:user) { create(:user) }
  let(:rybbit_script) { "#{Rybbit::HOST}/api/script.js" }

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    sign_in user
  end

  def choose(decision)
    patch product_analytics_consent_path, params: { decision: }, headers: { 'HTTP_REFERER' => imports_url }
  end

  describe 'before the user has chosen' do
    it 'asks for the choice and loads no Rybbit, on every layout' do
      [imports_path, map_v2_path].each do |path|
        get path

        expect(response.body).not_to include(rybbit_script)
        expect(response.body).to include('id="product-analytics-choice"')
      end
    end

    it 'clears the Rybbit IDs a browser may still hold' do
      get imports_path

      expect(response.body).to include('data-controller="analytics-storage-cleanup"')
    end
  end

  it 'loads Rybbit and stops asking once the user allows it' do
    choose('granted')

    expect(response).to redirect_to(imports_url)
    expect(response).to have_http_status(:see_other)
    expect(user.reload).to have_attributes(product_analytics_consent: true,
                                           product_analytics_consented_at: be_present)

    [imports_path, map_v2_path].each do |path|
      get path

      expect(response.body).to include(rybbit_script)
      expect(response.body).not_to include('id="product-analytics-choice"')
      expect(response.body).not_to include('analytics-storage-cleanup')
    end
  end

  it 'never loads Simple Analytics, which the privacy policy no longer lists' do
    user.update!(product_analytics_consent: true)

    [imports_path, map_v2_path].each do |path|
      get path

      expect(response.body).not_to include('simpleanalytics')
    end
  end

  it 'keeps Rybbit off pages whose title carries a trip or place name' do
    user.update!(product_analytics_consent: true)

    get imports_path

    script = Nokogiri::HTML(response.body).at_css("script[src='#{rybbit_script}']")
    expect(JSON.parse(script['data-skip-patterns'])).to include('/trips/**', '/places/**')
  end

  it 'loads no Rybbit and stops asking once the user declines' do
    choose('declined')

    expect(user.reload.product_analytics_consent).to be(false)

    get imports_path
    expect(response.body).not_to include(rybbit_script)
    expect(response.body).not_to include('id="product-analytics-choice"')
  end

  it 'records the withdrawal of a consent given earlier' do
    choose('granted')
    choose('declined')

    expect(user.reload).to have_attributes(product_analytics_consent: false,
                                           product_analytics_revoked_at: be_present)
    get imports_path
    expect(response.body).not_to include(rybbit_script)
  end

  it 'lets the user change the choice in the settings' do
    get settings_general_index_path
    expect(response.body).to include('id="product-analytics-setting"')

    choose('granted')
    get settings_general_index_path
    expect(response.body).to include('value="declined"')
  end

  it 'rejects an unknown decision' do
    choose('maybe')

    expect(response).to have_http_status(:unprocessable_content)
    expect(user.reload.product_analytics_consent).to be_nil
  end

  context 'on a self-hosted instance' do
    before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

    it 'neither asks nor loads Rybbit' do
      get imports_path

      expect(response.body).not_to include(rybbit_script)
      expect(response.body).not_to include('product-analytics-choice')
      expect(response.body).not_to include('analytics-storage-cleanup')
    end

    it 'does not accept a choice' do
      choose('granted')

      expect(response).to have_http_status(:not_found)
    end
  end
end
