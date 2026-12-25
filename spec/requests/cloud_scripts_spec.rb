# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Cloud script loading', type: :request do
  let(:user) { create(:user, product_analytics_consent: true) }
  let(:transaction) { 'txn_01h12345678901234567890123' }
  let(:paddle) { 'cdn.paddle.com' }
  let(:rybbit) { "#{Rybbit::HOST}/api/script.js" }

  before do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    allow(DawarichSettings).to receive(:registration_enabled?).and_return(true)
    stub_const('ENV', ENV.to_hash.merge('GOOGLE_ADS_ID' => 'AW-test', 'PARTNERO_PROGRAM_ID' => 'test',
                                        'POSTHOG_ENABLED' => 'true'))
  end

  def context
    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    doc.at_css('meta[name="script-context"][data-turbo-track="reload"]')['content']
  end

  it 'isolates credentials even when analytics is enabled and a payment parameter is supplied' do
    sign_in user
    [edit_user_registration_path, settings_general_index_path, settings_integrations_path].each do |path|
      get path, params: { _ptxn: transaction }
      expect(context).to eq('private')
      [paddle, rybbit, 'posthog-', 'googletagmanager.com', 'app.partnero.com'].each do |src|
        expect(response.body).not_to include(src)
      end
    end
  end

  it 'isolates the account deletion page, whose URL carries the deletion token' do
    sign_in user
    get user_destroy_confirmation_path(token: Users::IssueDestroyToken.new(user).call)

    expect(context).to eq('private')
    [paddle, rybbit, 'posthog-', 'googletagmanager.com', 'app.partnero.com'].each do |src|
      expect(response.body).not_to include(src)
    end
  end

  it 'leaves ordinary app pages and the map free of checkout and signup scripts' do
    sign_in user
    [imports_path, map_v2_path].each do |path|
      get path
      expect(context).to eq('standard')
      expect(response.body).to include(rybbit)
      [paddle, 'googletagmanager.com', 'app.partnero.com'].each { |src| expect(response.body).not_to include(src) }
    end
  end

  it 'keeps signup attribution off the sign-in page' do
    get new_user_registration_path
    expect(context).to eq('signup')
    expect(response.body).to include('googletagmanager.com', 'app.partnero.com')
    expect(response.body).not_to include(paddle)

    get new_user_session_path
    expect(context).to eq('private')
    expect(response.body).not_to include('googletagmanager.com')
    expect(response.body).not_to include('app.partnero.com')
  end

  it 'initializes Paddle only on Cloud transaction links' do
    sign_in user
    get imports_path, params: { _ptxn: transaction }
    expect(context).to eq('payment')
    expect(response.body).to include(paddle)
    expect(response.body).not_to include(rybbit)

    get imports_path, params: { _ptxn: 'unrelated' }
    expect(response.body).not_to include(paddle)

    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
    get imports_path, params: { _ptxn: transaction }
    expect(response.body).not_to include(paddle)
  end
end
