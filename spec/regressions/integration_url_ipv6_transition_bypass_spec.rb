# frozen_string_literal: true

require 'rails_helper'

# NAT64, 6to4 and Teredo addresses carry an IPv4 address inside an IPv6 one.
# A network with a NAT64 gateway or 6to4 relay delivers them to that IPv4
# host, so the embedded address must pass the same blocklist.
RSpec.describe 'Integration URLs resolving to an IPv6 transition address' do
  let(:test_class) do
    Class.new do
      include UrlValidatable
      public :validate_integration_url!, :resolve_integration_addresses!
    end
  end

  subject(:validator) { test_class.new }

  {
    'NAT64 cloud metadata'       => '64:ff9b::a9fe:a9fe',
    'local NAT64 cloud metadata' => '64:ff9b:1::a9fe:a9fe',
    # RFC 6052 places the IPv4 address by prefix length, skipping bits 64–71.
    # The last 32 bits hold a public address, so only the real position blocks.
    'local NAT64 /48 cloud metadata' => '64:ff9b:1:a9fe:a9:fe00:5db8:d822',
    'local NAT64 /56 cloud metadata' => '64:ff9b:1:a9:fe:a9fe:5db8:d822',
    '6to4 cloud metadata'        => '2002:a9fe:a9fe::1',
    'Teredo'                     => '2001:0:4136:e378:8000:63bf:3fff:fdd2'
  }.each do |label, address|
    it "rejects #{label} on self-hosted" do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
      stub_host_addresses('metadata.example.test', address)

      expect { validator.validate_integration_url!('http://metadata.example.test') }
        .to raise_error(UrlValidatable::BlockedUrlError, /blocked/i)
    end
  end

  {
    'NAT64 loopback' => '64:ff9b::7f00:1',
    '6to4 RFC1918'   => '2002:c0a8:010a::1',
    'local NAT64 /64 RFC1918' => '64:ff9b:1:0:a:0:100:1'
  }.each do |label, address|
    it "rejects #{label} on cloud" do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      stub_host_addresses('internal.example.test', address)

      expect { validator.validate_integration_url!('http://internal.example.test') }
        .to raise_error(UrlValidatable::BlockedUrlError, /blocked/i)
    end
  end

  # An IPv6-only host reaches IPv4-only services through DNS64/NAT64, so the
  # connection must keep going to the IPv6 address.
  it 'allows a NAT64 address of a public host and connects to it as IPv6' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    stub_host_addresses('immich.example.test', '64:ff9b::5db8:d822')

    expect(validator.resolve_integration_addresses!('http://immich.example.test')).to eq(['64:ff9b::5db8:d822'])
  end
end
