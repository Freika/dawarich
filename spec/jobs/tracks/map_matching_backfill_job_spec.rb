# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::MapMatchingBackfillJob do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:endpoint) { 'https://app.chibigeo.com/v1/map-match' }

  before do
    allow(DawarichSettings).to receive_messages(map_matching_enabled?: true, map_matching_provider: 'chibigeo',
                                                map_matching_api_key: 'matching-test')
    stub_host_addresses('app.chibigeo.com', '93.184.216.34')
    stub_request(:get, 'https://app.chibigeo.com/v1/version').to_return(body: { data: { version: '1' } }.to_json)
  end

  def recorded(owner = user, start: 100, modes: [:walking])
    track = create(:track, user: owner, start_at: Time.zone.at(start), end_at: Time.zone.at(start + 10 * modes.size))
    (0..modes.size).each do |i|
      create(:point, user: owner, track:, timestamp: start + 10 * i, longitude: 13.4 + i * 0.01, latitude: 52.5)
    end
    modes.each_with_index do |mode, i|
      from = Time.zone.at(start + 10 * i)
      create(:track_segment, :anchored, track:, transportation_mode: mode, start_at: from, end_at: from + 10.seconds)
    end
    track
  end

  it 'counts requests rather than tracks and leaves oversized, processed and other users’ tracks alone' do
    other = recorded(create(:user))
    done = recorded(start: 200)
    done.update_columns(map_matching_status: :matched)
    small = recorded(start: 300)
    large = recorded(modes: %i[walking driving])
    expect { described_class.perform_now(user.id, 'chibigeo', 1) }.to have_enqueued_job(Tracks::MapMatchJob).once
    expect(small.reload).to be_map_matching_status_pending
    expect(done.reload).to be_map_matching_status_matched
    expect(other.reload.map_matching_status).to be_nil
    expect(large.reload.map_matching_status).to be_nil
  end

  it 'cannot spend the same budget again on retries or redelivery' do
    track = recorded
    request = stub_request(:post, endpoint).to_return(status: 503)
    perform_enqueued_jobs { described_class.perform_now(user.id, 'chibigeo', 1) }
    expect(request).to have_been_requested.once
    expect(track.reload).to be_map_matching_status_failed
  end

  it 'ends the history attempt when the trace upload times out' do
    track = recorded
    request = stub_request(:post, endpoint).to_raise(Net::WriteTimeout)
    perform_enqueued_jobs { described_class.perform_now(user.id, 'chibigeo', 1) }
    expect(request).to have_been_requested.once
    expect(track.reload).to be_map_matching_status_failed
    expect(track.map_matching_data.dig('error', 'code')).to eq('connection_failed')
  end

  it 'reclaims an abandoned history request only on a fresh budget and fences off the old job' do
    track = recorded
    described_class.perform_now(user.id, 'chibigeo', 1)
    first = enqueued_jobs.last
    expect { described_class.perform_now(user.id, 'chibigeo', 1) }.not_to have_enqueued_job(Tracks::MapMatchJob)

    travel 2.hours do
      expect { described_class.perform_now(user.id, 'chibigeo', 1) }.to have_enqueued_job(Tracks::MapMatchJob).once
      expect(MapMatching::Processor).not_to receive(:new)
      ActiveJob::Base.execute(first)
      expect(track.reload).to be_map_matching_status_pending
    end
  end

  it 'does not allocate another track if a scan is redelivered' do
    recorded
    recorded(start: 300)
    job = described_class.new(user.id, 'chibigeo', 1)
    expect { 2.times { job.perform_now } }.to have_enqueued_job(Tracks::MapMatchJob).once
  end

  it 'stops after the provider changes or the user is excluded' do
    recorded
    expect { described_class.perform_now(user.id, 'atlas', 1) }.not_to have_enqueued_job
    Flipper.enable(:map_matching_shadow_mode)
    expect { described_class.perform_now(user.id, 'chibigeo', 1) }.not_to have_enqueued_job
  end

  it 'pauses between batches and passes only the remaining request budget' do
    stub_const('Tracks::MapMatchingBackfillJob::BATCH_SIZE', 1)
    recorded
    newest = recorded(start: 300)
    expect { described_class.perform_now(user.id, 'chibigeo', 3) }
      .to have_enqueued_job(described_class).with(user.id, 'chibigeo', 2, newest.id)
      .at(a_value_within(2.seconds).of(1.minute.from_now))
  end
end
