# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Merging detected trips', type: :request do
  let(:user) { create(:user) }
  let!(:trips) do
    Array.new(4) do |index|
      start = (10 - index * 2).days.ago
      create(:trip, user:, origin: :detected, started_at: start, ended_at: start + 1.day, description: nil)
    end
  end
  let(:ids) { trips.map(&:id) }

  before { sign_in user }

  def merge(selection = ids)
    post merge_trips_path, params: { trip_ids: selection }
  end

  it 'shows only eligible trips in a confirmation form, including across pages' do
    create_list(:trip, 6, user:)
    trips.last.update!(user_edited_at: Time.current)
    get trips_path
    expect(response.body).to include(merge_trips_path)
    get merge_trips_path
    form = Nokogiri::HTML(response.body).at_css('form[data-turbo-confirm]')
    expect(form.css('input[type=checkbox]').pluck('value')).to eq(ids.first(3).reverse.map(&:to_s))
  end

  it 'does not offer a merge when a protected trip separates the only eligible pair' do
    trips.second.update!(origin: :manual)
    trips.last.update!(user_edited_at: Time.current)
    get trips_path
    expect(response.body).not_to include(merge_trips_path)
    get merge_trips_path
    expect(response).to redirect_to(trips_path)
  end

  it 'keeps separate runs in separate forms' do
    create(:trip, user:, started_at: trips.second.ended_at + 1.hour, ended_at: trips.third.started_at - 1.hour)
    get merge_trips_path
    forms = Nokogiri::HTML(response.body).css('form[data-turbo-confirm]')
    groups = forms.map { |form| form.css('input[type=checkbox]').pluck('value').map(&:to_i) }
    expect(groups).to eq([ids.last(2).reverse, ids.first(2).reverse])
  end

  it 'excludes trips touching a protected trip at either boundary' do
    create(:trip, user:, started_at: trips.second.ended_at, ended_at: trips.third.started_at)

    get merge_trips_path
    expect(response).to redirect_to(trips_path)
    [ids.first(2), ids.last(2)].each do |pair|
      expect { merge(pair) }.not_to change(Trip, :count)
    end
  end

  it 'ignores a calculation that began before the merge and finished after it' do
    old_trip = trips.first
    allow(Trip).to receive(:find).and_call_original
    allow(Trip).to receive(:find).with(old_trip.id).and_return(old_trip)
    allow(old_trip).to receive(:calculate_distance) do
      old_trip.distance = 101
      merge
      user.trips.where(id: old_trip.id).update_all(distance: 900)
    end

    token = SecureRandom.uuid
    Rails.cache.write(Trips::CalculateAllJob.pending_key(old_trip.id, token), 1, raw: true)
    Trips::CalculateDistanceJob.perform_now(old_trip.id, 'km', token)
    expect(old_trip.reload.distance).to eq(900)
    expect(old_trip.last_recalculated_at).to be_present
  end

  it 'keeps one edited trip with the complete range and recalculates it, even after redetection' do
    periods = trips.map { |trip| Trips::Detection::Candidates::Candidate.new(trip.started_at, trip.ended_at) }
    first = trips.first
    expect { merge(ids.reverse) }.to have_enqueued_job(Trips::CalculateAllJob).with(first.id, anything).once
    expect(response).to redirect_to(trip_path(first))
    expect { follow_redirect! }.not_to have_enqueued_job(Trips::CalculateAllJob)
    expect(user.trips.reload).to eq([first])
    expect(first.reload.started_at).to eq(periods.first.started_at)
    expect(first.ended_at).to eq(periods.last.ended_at)
    expect(first.user_edited_at).to be_present
    expect(first).to be_origin_detected
    expect(first.distance).to be_nil
    expect(first.path).to be_nil
    expect(user.trip_detection_dismissals).to be_empty
    Trips::Detection::Reconciler.new(user, periods).call
    expect(user.trips.reload).to eq([first])
  end

  it 'rejects skipped, stale, duplicate, malformed and foreign IDs without changing anything' do
    other = create(:trip, origin: :detected)
    [ids.values_at(0, 2), [ids.first], [ids.first] * 2, ids + [other.id], ids + [0], ids.join(','), nil].each do |bad|
      expect { merge(bad) }.not_to change(Trip, :count)
      expect(response).to redirect_to(merge_trips_path)
    end
    expect(user.trips.where.not(user_edited_at: nil)).to be_empty
  end

  it 'rechecks manual and edited trips at submit time and cannot bridge a protected trip' do
    trips.second.update!(origin: :manual)
    trips.last.update!(user_edited_at: Time.current)
    expect { merge(ids.first(2)) }.not_to change(Trip, :count)
    expect { merge(ids.last(2)) }.not_to change(Trip, :count)
    expect { merge(ids.values_at(0, 2)) }.not_to change(Trip, :count)
  end

  it 'protects notes and shared links even when the edited marker is missing' do
    create(:note, user:, attachable: trips.first, noted_at: trips.first.started_at + 1.hour)
    create(:shared_link, user:, resource_type: :trip, resource_id: trips.last.id)
    user.trips.update_all(user_edited_at: nil)
    expect { merge(ids.first(2)) }.not_to change(Trip, :count)
    expect { merge(ids.last(2)) }.not_to change(Trip, :count)
  end

  it 'does not offer or accept trips outside a Lite data window' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
    lite = create(:user, plan: :lite, skip_auto_trial: true)
    old = create(:trip, user: lite, origin: :detected, started_at: 3.years.ago, ended_at: 2.years.ago)
    expect(Trips::Detection::Merge.eligible(lite)).not_to include(old)
  end

  it 'waits for the user to retry if detection is busy' do
    allow(Trips::Detection::RunLock).to receive(:try_with).with(user.id).and_return(false)
    expect { merge }.not_to change(Trip, :count)
    expect(response).to redirect_to(merge_trips_path)
  end

  it 'requires authentication' do
    sign_out user
    expect { merge }.not_to change(Trip, :count)
    expect(response).to redirect_to(new_user_session_path)
  end
end
