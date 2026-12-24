# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Immich::ExternalDomain do
  subject(:external_domain) { described_class.new('https://immich.test', 'key', known:).call }

  let(:known) { nil }

  before { stub_host_addresses('immich.test', '93.184.216.34') }

  def stub_config(status: 200, body: '{}')
    stub_request(:get, 'https://immich.test/api/config')
      .with(headers: { 'x-api-key' => 'key' }).to_return(status:, body:)
  end

  def config_with(domain)
    { server: { externalDomain: domain } }.to_json
  end

  it 'returns the domain without a trailing slash' do
    stub_config(body: config_with('https://photos.example.com/'))

    expect(external_domain).to eq('https://photos.example.com')
  end

  it 'is nil when Immich has none set' do
    stub_config(body: config_with(''))

    expect(external_domain).to be_nil
  end

  it 'is nil and warns about the permission the key is missing' do
    stub_config(status: 403)
    allow(Rails.logger).to receive(:warn)

    expect(external_domain).to be_nil
    expect(Rails.logger).to have_received(:warn).with(/userConfig\.read/)
  end

  it 'is nil on an Immich version without the endpoint' do
    stub_config(status: 404)

    expect(external_domain).to be_nil
  end

  it 'refuses anything but a web address' do
    stub_config(body: config_with('javascript://example.com/%0Aalert(1)'))

    expect(external_domain).to be_nil
  end

  it 'refuses a query or a fragment, which could carry markup and breaks links' do
    ['https://photos.example.com/?"><img src=x onerror=alert(1)>', 'https://photos.example.com/#top'].each do |domain|
      stub_config(body: config_with(domain))

      expect(described_class.new('https://immich.test', 'key').call).to be_nil
    end
  end

  context 'when a domain is already known' do
    let(:known) { 'https://photos.example.com' }

    it 'keeps it when Immich fails to answer' do
      [502, 429].each do |status|
        stub_config(status:)
        expect(described_class.new('https://immich.test', 'key', known:).call).to eq(known)
      end

      stub_request(:get, 'https://immich.test/api/config').to_timeout
      expect(described_class.new('https://immich.test', 'key', known:).call).to eq(known)
    end

    it 'drops it when Immich refuses the key, has no endpoint or has none set' do
      [{ status: 401 }, { status: 403 }, { status: 404 }, { body: config_with('') }].each do |response|
        stub_config(**response)

        expect(described_class.new('https://immich.test', 'key', known:).call).to be_nil
      end
    end
  end

  it 'is nil for an unexpected or unreadable response' do
    ['[]', '{"server":[]}', '<html>'].each do |body|
      stub_config(body:)

      expect(described_class.new('https://immich.test', 'key').call).to be_nil
    end
  end

  it 'is nil when Immich is unreachable' do
    stub_request(:get, 'https://immich.test/api/config').to_raise(Errno::ECONNREFUSED)

    expect(external_domain).to be_nil
  end
end
