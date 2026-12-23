# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Subnets in APPLICATION_HOSTS' do
  def hosts_for(application_hosts)
    ApplicationHosts.for_rails('APPLICATION_HOSTS' => application_hosts)
  end

  def status_for(application_hosts, host)
    app = ActionDispatch::HostAuthorization.new(->(_env) { [200, {}, []] }, hosts_for(application_hosts))
    app.call(Rack::MockRequest.env_for('/', 'HTTP_HOST' => host)).first
  end

  def expect_access(application_hosts, allowed:, blocked:)
    allowed.each { |host| expect([host, status_for(application_hosts, host)]).to eq([host, 200]) }
    blocked.each { |host| expect([host, status_for(application_hosts, host)]).to eq([host, 403]) }
  end

  it 'allows every address of an IPv4 subnet, on any port' do
    expect_access(
      'dawarich.example.test, 172.16.0.0/12',
      allowed: %w[172.16.0.1 172.31.255.254:3000 dawarich.example.test],
      blocked: %w[172.32.0.1 10.0.0.1:3000 172.16.0.1.example.test other.example.test [fd00::1]:3000]
    )
  end

  it 'allows every address of an IPv6 subnet, with and without a port' do
    expect_access('fd00::/8', allowed: %w[[fd00::1] [fdff::1]:3000], blocked: %w[[fe80::1] [fe80::1]:3000 172.16.0.1])
  end

  it 'keeps the meaning of names, leading dots, ports and single addresses' do
    expect_access(
      'dawarich.example.test, .example.org, maps.example.com:8443, 192.168.1.10, ::1',
      allowed: %w[dawarich.example.test:3000 example.org maps.example.org maps.example.com:8443 192.168.1.10:3000 ::1],
      blocked: %w[www.dawarich.example.test maps.example.com 192.168.1.11 [::1]:3000]
    )
  end

  it 'allows every host when the value is empty, and only localhost when it is unset' do
    expect(status_for('', 'anything.example.test')).to eq(200)
    expect(ApplicationHosts.for_rails({})).to eq(['localhost'])
  end

  ['172.16.0.0/33', '172.16.0.0/', '/12', 'example.test/24', 'https://example.test', 'fd00::/129'].each do |entry|
    it "blocks every host instead of failing to boot when the only entry is the malformed subnet #{entry}" do
      allow(ApplicationHosts).to receive(:warn)

      expect_access(entry, allowed: [], blocked: %w[172.16.0.1 example.test localhost])
    end
  end

  it 'names a malformed subnet in the log and still applies the other entries' do
    expect do
      expect(status_for('172.16.0.0/33, 10.0.0.0/8', '10.1.2.3')).to eq(200)
    end.to output(%r{APPLICATION_HOSTS.*"172\.16\.0\.0/33"}).to_stderr
  end

  it 'logs nothing for valid entries' do
    expect { hosts_for('localhost,::1,127.0.0.1,172.16.0.0/12,fd00::/8') }.not_to output.to_stderr
  end

  describe 'the host used in links' do
    it 'is the first entry that is a single host' do
      allow(ApplicationHosts).to receive(:warn)

      expect(ApplicationHosts.url_host(hosts_for('172.16.0.0/12, 10.0.0.0/99, dawarich.example.test, b.test')))
        .to eq('dawarich.example.test')
    end

    it 'falls back to localhost when only subnets are listed' do
      expect(ApplicationHosts.url_host(hosts_for('172.16.0.0/12'))).to eq('localhost')
    end
  end
end
