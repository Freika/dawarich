# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Places::ReattributeSuggestedVisits do
  let(:user) { create(:user) }
  let(:lat) { 52.52 }
  let(:lon) { 13.405 }

  def north(meters) = meters / 111_320.0

  def visit_at(distance, **attributes)
    visit = create(
      :visit,
      { user: user, place: nil, status: :suggested,
        detection_version: Visits::Detection::VERSION,
        started_at: 2.days.ago, ended_at: 2.days.ago + 1.hour, duration: 60 }.merge(attributes)
    )
    create(:point, user: user, visit: visit, latitude: lat + north(distance), longitude: lon,
                   lonlat: "POINT(#{lon} #{lat + north(distance)})")
    visit
  end

  it 'attributes an unplaced Suggested Visit inside a newly created Place' do
    visit = visit_at(20, location_label: 'Old address')
    place = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 50)

    count = described_class.new(user: user, changed_place: place).call

    expect(count).to eq(1)
    expect(visit.reload).to have_attributes(place_id: place.id, location_label: 'Cafe')
  end

  it 'weights Visit points by accuracy like detection does' do
    visit = visit_at(20, location_label: 'Old address')
    Point.where(visit: visit).update_all(accuracy: 5)
    create(:point, user: user, visit: visit, accuracy: 500, latitude: lat + north(400), longitude: lon,
                   lonlat: "POINT(#{lon} #{lat + north(400)})")
    place = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 50)

    described_class.new(user: user, changed_place: place).call

    expect(visit.reload).to have_attributes(place_id: place.id, location_label: 'Cafe')
  end

  it 'skips a legacy Place without lonlat, as detection does' do
    legacy = create(:place, user: user, name: 'Legacy', latitude: lat, longitude: lon, visit_radius: 50)
    legacy.update_column(:lonlat, nil)
    visit = visit_at(20, location_label: 'Old address')
    place = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 50)

    described_class.new(user: user, changed_place: place).call

    expect(visit.reload.place_id).to eq(place.id)
  end

  it 'removes a stale association after a Place moves away' do
    place = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 50)
    visit = visit_at(20, place: place, location_label: 'Cafe')
    place.update!(latitude: lat + north(500))

    described_class.new(user: user, changed_place: place).call

    expect(visit.reload).to have_attributes(place_id: nil, location_label: nil)
  end

  it 'keeps a detached Visit label that did not come from the Place' do
    place = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 50)
    visit = visit_at(20, place: place, location_label: 'Main Street 5')
    place.update!(latitude: lat + north(500))

    described_class.new(user: user, changed_place: place).call

    expect(visit.reload).to have_attributes(place_id: nil, location_label: 'Main Street 5')
  end

  it 'replaces the association using radius, distance, then stable ID precedence' do
    broad = create(:place, user: user, name: 'Campus', latitude: lat, longitude: lon, visit_radius: 200)
    visit = visit_at(10, place: broad, location_label: broad.name)
    specific = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 25)

    described_class.new(user: user, changed_place: specific).call

    expect(visit.reload).to have_attributes(place_id: specific.id, location_label: 'Cafe')
  end

  it 'moves a Suggested Visit to a manual Place even when an automatic Place of equal radius is closer' do
    address = create(:place, user:, source: :photon, latitude: lat, longitude: lon, visit_radius: 50)
    visit = visit_at(5, place: address, location_label: address.name)
    home = create(:place, user:, source: :manual, name: 'Home', latitude: lat + north(30), longitude: lon,
                          visit_radius: 50)

    described_class.new(user:, changed_place: home).call

    expect(visit.reload).to have_attributes(place_id: home.id, location_label: 'Home')
  end

  it 'skips a Visit whose move would duplicate another Visit at that Place and start' do
    broad = create(:place, user: user, name: 'Campus', latitude: lat, longitude: lon, visit_radius: 200)
    started_at = 2.days.ago.change(usec: 0)
    specific = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 25)
    already_there = visit_at(10, place: specific, location_label: specific.name, started_at:)
    duplicate = visit_at(10, place: broad, location_label: broad.name, started_at:)
    unplaced = visit_at(15, started_at: started_at - 1.day, ended_at: started_at - 1.day + 1.hour)

    allow(Rails.logger).to receive(:info).and_call_original

    count = described_class.new(user: user, changed_place: specific).call

    expect(count).to eq(1)
    expect(Rails.logger).to have_received(:info).with(a_string_including("Visit #{duplicate.id}"))
    expect(duplicate.reload.place).to eq(broad)
    expect(already_there.reload.place).to eq(specific)
    expect(unplaced.reload.place).to eq(specific)
  end

  it 'checks the Place a Suggested Visit leaves for orphaning' do
    discovered = create(:place, user: user, name: 'Somewhere', source: :photon, latitude: lat, longitude: lon,
                                visit_radius: 200)
    visit_at(10, place: discovered, location_label: discovered.name)
    specific = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 25)

    expect { described_class.new(user: user, changed_place: specific).call }
      .to have_enqueued_job(Places::DeleteIfOrphanJob).with(discovered.id).once
  end

  it 'deletes a discovered Place once its last Suggested Visit moves to another Place' do
    discovered = create(:place, user: user, name: 'Somewhere', source: :photon, latitude: lat, longitude: lon,
                                visit_radius: 200)
    visit_at(10, place: discovered, location_label: discovered.name)
    specific = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 25)

    perform_enqueued_jobs(only: Places::DeleteIfOrphanJob) do
      described_class.new(user: user, changed_place: specific).call
    end

    expect(Place.exists?(discovered.id)).to be(false)
  end

  it 'does not alter Confirmed Visits' do
    original = create(:place, user: user, name: 'Original', latitude: lat, longitude: lon, visit_radius: 100)
    confirmed = visit_at(10, place: original, status: :confirmed, location_label: original.name)
    specific = create(:place, user: user, name: 'Specific', latitude: lat, longitude: lon, visit_radius: 20)

    expect do
      described_class.new(user: user, changed_place: specific).call
    end.not_to(change { confirmed.reload.attributes.slice('place_id', 'location_label') })
  end

  it 'does not overwrite a Visit the user confirms while reattribution runs' do
    original = create(:place, user: user, name: 'Original', latitude: lat, longitude: lon, visit_radius: 100)
    visit = visit_at(10, place: original, location_label: original.name)
    specific = create(:place, user: user, name: 'Specific', latitude: lat, longitude: lon, visit_radius: 20)
    allow(Place).to receive(:attribution_for).and_wrap_original do |method, *args, **kwargs|
      visit.update_columns(status: Visit.statuses[:confirmed])
      method.call(*args, **kwargs)
    end

    described_class.new(user: user, changed_place: specific).call

    expect(visit.reload).to have_attributes(status: 'confirmed', place_id: original.id, location_label: 'Original')
  end

  it 'does not alter imported or annotated Suggested Visits' do
    original = create(:place, user: user, name: 'Original', latitude: lat, longitude: lon, visit_radius: 100)
    imported = visit_at(10, place: original, import_id: 42, location_label: original.name)
    annotated = visit_at(10, place: original, location_label: original.name)
    create(:note, user: user, attachable: annotated)
    specific = create(:place, user: user, name: 'Specific', latitude: lat, longitude: lon, visit_radius: 20)

    expect do
      described_class.new(user: user, changed_place: specific).call
    end.not_to(
      change do
        [imported, annotated].map { |visit| visit.reload.attributes.slice('place_id', 'location_label') }
      end
    )
  end

  it 'only evaluates Visits with points near the changed Place' do
    straddling = visit_at(3_000, location_label: 'Far away')
    create(:point, user: user, visit: straddling, latitude: lat - north(3_000), longitude: lon,
                   lonlat: "POINT(#{lon} #{lat - north(3_000)})")
    place = create(:place, user: user, name: 'Cafe', latitude: lat, longitude: lon, visit_radius: 50)

    described_class.new(user: user, changed_place: place).call

    expect(straddling.reload.place_id).to be_nil
  end

  it 'does not touch a Suggested Visit outside the affected Place' do
    distant = create(:place, user: user, name: 'Distant', latitude: lat + north(1_000), longitude: lon)
    visit = visit_at(1_000, place: distant, location_label: distant.name)
    changed = create(:place, user: user, latitude: lat, longitude: lon, visit_radius: 50)

    expect do
      described_class.new(user: user, changed_place: changed).call
    end.not_to(change { visit.reload.attributes.slice('place_id', 'location_label') })
  end

  describe 'archiving', :archive do
    it 'moves Suggested Visits to an active Place while keeping Confirmed Visits and the archived Place' do
      original = create(:place, user:, source: :photon, latitude: lat, longitude: lon, visit_radius: 25)
      active = create(:place, user:, latitude: lat, longitude: lon, visit_radius: 100)
      suggested = visit_at(10, place: original, location_label: original.name)
      confirmed = visit_at(10, place: original, status: :confirmed, started_at: 1.day.ago, ended_at: 1.day.ago + 1.hour,
                               location_label: original.name)

      perform_enqueued_jobs(only: [Places::ReattributeSuggestedVisitsJob, Places::DeleteIfOrphanJob]) do
        original.update!(archived: true)
      end

      expect(suggested.reload.place).to eq(active)
      expect(confirmed.reload.place).to eq(original)
      expect(Place.exists?(original.id)).to be(true)
    end

    it 'unplaces Suggested Visits on archive and reclaims them on unarchive' do
      original = create(:place, user:, latitude: lat, longitude: lon, visit_radius: 25)
      suggested = visit_at(10, place: original, location_label: original.name)

      perform_enqueued_jobs(only: Places::ReattributeSuggestedVisitsJob) { original.update!(archived: true) }
      expect(suggested.reload.place).to be_nil
      perform_enqueued_jobs(only: Places::ReattributeSuggestedVisitsJob) { original.update!(archived: false) }
      expect(suggested.reload.place).to eq(original)
    end
  end
end
