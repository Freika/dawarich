# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OwnTracks::RecParser do
  # Oj's object mode turns a "^o" key into an instance of the named class,
  # which lets an uploaded .rec file build arbitrary Ruby objects.
  before { stub_const('RecParserProbe', Class.new { attr_reader :marker }) }

  it 'returns records as plain hashes' do
    line = "2024-01-01T00:00:00Z\t*\t{\"_type\":\"location\",\"lat\":52.5,\"lon\":13.4,\"tst\":1704067200}"

    expect(described_class.new(line).call).to eq(
      [{ '_type' => 'location', 'lat' => 52.5, 'lon' => 13.4, 'tst' => 1_704_067_200 }]
    )
  end

  it 'does not instantiate a class named in the record' do
    line = "2024-01-01T00:00:00Z\t*\t{\"^o\":\"RecParserProbe\",\"marker\":\"x\"}"

    record = described_class.new(line).call.first

    expect(record).to eq('^o' => 'RecParserProbe', 'marker' => 'x')
  end
end
