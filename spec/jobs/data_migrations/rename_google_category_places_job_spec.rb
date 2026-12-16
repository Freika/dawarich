# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataMigrations::RenameGoogleCategoryPlacesJob do
  include ActiveJob::TestHelper

  let(:user) { create(:user) }

  def google_place(name, **attributes)
    create(:place, user:, name:, geodata: { 'external_place_id' => "google:#{SecureRandom.hex(4)}" }, **attributes)
  end

  def photon_enabled(enabled)
    allow(Geocoding::Config).to receive(:for).and_return(instance_double(Geocoding::Config, enabled?: enabled))
  end

  it "renames places called after Google's category and looks their names up" do
    photon_enabled(true)
    places = ['Unknown', 'Searched Address', 'Frequent place', 'Aliased Location', 'FREQUENT_PLACE'].map do |name|
      google_place(name)
    end

    described_class.perform_now

    expect(places.map { |place| place.reload.name }.uniq).to eq([Place::DEFAULT_NAME])
    places.each { |place| expect(Places::NameFetchingJob).to have_been_enqueued.with(place.id).once }
  end

  it 'unlocks a name an earlier upgrade had locked, so the lookup can replace it' do
    photon_enabled(true)
    place = google_place('Unknown', name_locked_at: 1.month.ago)

    described_class.perform_now

    expect(place.reload).not_to be_name_locked
  end

  it 'keeps Home, Work, real names and places that did not come from Google' do
    photon_enabled(true)
    kept = [google_place('Home'), google_place('Work'), google_place('Unknown Pleasures Records'),
            create(:place, user:, name: 'Unknown')]

    expect { described_class.perform_now }.not_to(change { kept.map { |place| place.reload.attributes } })
    expect(Places::NameFetchingJob).not_to have_been_enqueued
  end

  it 'takes the old name off the visits and keeps the names the user gave them' do
    photon_enabled(true)
    place = google_place('Unknown')
    imported = create(:visit, user:, place:, name: 'Unknown', location_label: 'Unknown')
    named = create(:visit, user:, place:, name: 'Dentist', location_label: 'Unknown',
                           started_at: 3.days.ago, ended_at: 3.days.ago + 1.hour)

    described_class.perform_now

    expect(imported.reload).to have_attributes(name: nil, location_label: Place::DEFAULT_NAME)
    expect(named.reload).to have_attributes(name: 'Dentist', location_label: Place::DEFAULT_NAME)
  end

  it 'gives the place and its visit the name found, and keeps the Google ID another import matches on' do
    configure_instance_geocoding
    place = google_place('Unknown')
    google_id = place.geodata['external_place_id']
    visit = create(:visit, user:, place:, name: 'Unknown', location_label: 'Unknown')
    shop = { 'properties' => { 'name' => 'Synthetic Hardware Shop', 'city' => 'Synthetic Town' } }
    allow(Geocoder).to receive(:search).and_return([double(data: shop)])

    perform_enqueued_jobs(only: Places::NameFetchingJob) { described_class.perform_now }

    expect(place.reload.name).to include('Synthetic Hardware Shop')
    expect(visit.reload.display_name).to eq(place.name)
    expect(place.geodata['external_place_id']).to eq(google_id)
  end

  it 'clears a category name on an imported visit whose place has another name' do
    photon_enabled(true)
    import = create(:import, user:, source: :google_phone_takeout)
    imported = create(:visit, user:, import_id: import.id, place: google_place('Home'), name: 'Searched Address')
    own = create(:visit, user:, place: google_place('Home'), name: 'Unknown', started_at: 3.days.ago,
                         ended_at: 3.days.ago + 1.hour)

    described_class.perform_now

    expect(imported.reload.display_name).to eq('Home')
    expect(own.reload.name).to eq('Unknown')
  end

  it 'does not turn stops without a Google ID into Home when the place they share has that name' do
    photon_enabled(true)
    import = create(:import, user:, source: :google_phone_takeout)
    shared = create(:place, user:, name: 'Home', geodata: { 'external_place_id' => 'google:' })
    elsewhere = create(:visit, user:, import_id: import.id, place: shared, name: 'Searched Address')
    at_home = create(:visit, user:, import_id: import.id, place: shared, name: nil, started_at: 3.days.ago,
                             ended_at: 3.days.ago + 1.hour)

    described_class.perform_now

    expect(elsewhere.reload.display_name).to eq(Place::DEFAULT_NAME)
    expect(at_home.reload.display_name).to eq('Home')
  end

  it 'does not look up the one place that holds every stop without a Google ID' do
    photon_enabled(true)
    place = create(:place, user:, name: 'Unknown', geodata: { 'external_place_id' => 'google:' })

    described_class.perform_now

    expect(place.reload.name).to eq(Place::DEFAULT_NAME)
    expect(Places::NameFetchingJob).not_to have_been_enqueued
  end

  it 'queues the lookups on a retry after the queue failed' do
    photon_enabled(true)
    place = google_place('Unknown')
    allow(ActiveJob).to receive(:perform_all_later).and_raise(StandardError, 'Connection refused')
    expect { described_class.perform_now }.to raise_error(StandardError, 'Connection refused')

    allow(ActiveJob).to receive(:perform_all_later).and_call_original
    described_class.perform_now

    expect(Places::NameFetchingJob).to have_been_enqueued.with(place.id).once
  end

  it 'renames the places without a lookup when no geocoder is configured' do
    photon_enabled(false)
    place = google_place('Unknown')

    described_class.perform_now

    expect(place.reload.name).to eq(Place::DEFAULT_NAME)
    expect(Places::NameFetchingJob).not_to have_been_enqueued
  end

  it 'goes on with the other places when one can not be saved' do
    photon_enabled(true)
    broken = google_place('Unknown').tap { |place| place.update_column(:visit_radius, Place::MAX_VISIT_RADIUS + 1) }
    place = google_place('Unknown')

    described_class.perform_now

    expect(broken.reload.name).to eq('Unknown')
    expect(place.reload.name).to eq(Place::DEFAULT_NAME)
  end
end
