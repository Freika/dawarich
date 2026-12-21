# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Import geocoding schedule', type: :job do
  let(:import) { create(:import, status: :processing) }

  before { allow(DawarichSettings).to receive(:store_geodata?).and_call_original }

  it 'leaves imported points for the nightly sweep when immediate lookups are off' do
    configure_instance_geocoding(photon_api_host: 'photon.test.example.com', store_geodata: false)
    point = create(:point, user: import.user, import:)
    clear_enqueued_jobs

    expect { import.update!(status: :completed) }.not_to have_enqueued_job(Points::BackfillReverseGeocodingJob)

    Points::NightlyReverseGeocodingJob.perform_now
    expect(ReverseGeocodingJob).to have_been_enqueued.with('Point', point.id, force: false)
  end

  it 'stops a queued import batch if immediate lookups have since been disabled' do
    configure_instance_geocoding
    point = create(:point, user: import.user, import:)
    Sidekiq.redis { |redis| redis.del(Point.geocode_dedup_key(point.id)) }
    clear_enqueued_jobs
    import.update!(status: :completed)
    expect(Points::BackfillReverseGeocodingJob).to have_been_enqueued.with(import_id: import.id)
    configure_instance_geocoding(store_geodata: false)

    expect { perform_enqueued_jobs(only: Points::BackfillReverseGeocodingJob) }
      .not_to have_enqueued_job(ReverseGeocodingJob)
  end
end
