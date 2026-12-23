# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OwnTracks::Recorder::Client do
  let(:url) { 'https://recorder.test' }
  let(:client) do
    described_class.new('owntracks_recorder_url' => url, 'owntracks_recorder_username' => 'alex',
                        'owntracks_recorder_device' => 'phone')
  end

  it 'subdivides full pages using exclusive Recorder bounds even for repeated device timestamps' do
    stub_const('OwnTracks::Recorder::Client::PAGE_SIZE', 2)
    [['09', '14', [3, 3]], ['09', '12', [3]], ['11', '14', [3]]].each do |from, to, values|
      stub_request(:get, "#{url}/api/0/locations")
        .with(query: { user: 'alex', device: 'phone', limit: 2,
                       from: "2025-01-01T00:00:#{from}", to: "2025-01-01T00:00:#{to}" })
        .to_return(body: { data: values.map { |tst| { tst: } } }.to_json)
    end
    start = Time.utc(2025, 1, 1, 0, 0, 10).to_i
    batches = []
    client.each_batch(start, start + 4) { |batch| batches << batch }
    expect(batches).to eq([[{ 'tst' => 3 }], [{ 'tst' => 3 }]])
  end

  it 'fails a saturated second instead of silently truncating the range' do
    stub_const('OwnTracks::Recorder::Client::PAGE_SIZE', 1)
    stub_request(:get, %r{/locations}).to_return(body: '{"data":[{}]}')
    expect { client.each_batch(1, 2) { nil } }.to raise_error(described_class::Error)
  end

  it 'does not mistake an inaccessible device or a login page for success' do
    stub_request(:get, %r{/list}).to_return({ body: '{"error":"Cannot lsscan requested directory"}' },
                                            { body: '<html>login</html>' })
    2.times { expect(client.test[:success]).to be(false) }
  end
end
