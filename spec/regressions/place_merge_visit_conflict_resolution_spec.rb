# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Resolving visit conflicts during a place merge', type: :request do
  let(:user) { create(:user, email: 'synthetic-merge@example.test') }
  let(:started_at) { Time.zone.parse('2026-09-01 12:00:00') }
  let!(:survivor) do
    create(:place, user:, name: 'Synthetic ocean stop', latitude: -48.0, longitude: -123.0)
  end
  let!(:duplicate) do
    create(:place, user:, name: 'Synthetic ocean duplicate', latitude: -48.0001, longitude: -123.0001)
  end
  let!(:survivor_visit) do
    create(:visit, user:, place: survivor, status: :confirmed, started_at:, ended_at: started_at + 1.hour)
  end
  let!(:duplicate_visit) do
    create(:visit, user:, place: duplicate, status: :confirmed, started_at:, ended_at: started_at + 2.hours)
  end

  before { sign_in user }

  def merge_places
    post merge_place_path(survivor), params: { duplicate_place_id: duplicate.id }, as: :turbo_stream
  end

  it 'keeps distinct active visits separate and links both visits from the conflict alert' do
    merge_places

    expect(response).to have_http_status(:unprocessable_content)
    expect(survivor_visit.reload.place_id).to eq(survivor.id)
    expect(duplicate_visit.reload.place_id).to eq(duplicate.id)
    expect(Place.exists?(duplicate.id)).to be(true)

    alert = Nokogiri::HTML.fragment(response.body).at_css('[role="alert"]')
    expect(alert.text).to include("Visit ##{survivor_visit.id}", "Visit ##{duplicate_visit.id}")
    links = alert.css('a[href]').map { |link| [link.text, link['href']] }
    expected_links = [survivor_visit, duplicate_visit].map do |visit|
      ["Visit ##{visit.id}", map_v2_path(panel: 'timeline', date: '2026-09-01', visit_id: visit.id)]
    end
    expect(links).to include(*expected_links)
  end

  %i[survivor_visit duplicate_visit].each do |deleted_side|
    it "allows retrying the place merge after #{deleted_side} has been soft-deleted" do
      merge_places
      expect(response).to have_http_status(:unprocessable_content)

      removed_visit = public_send(deleted_side)
      removed_visit.soft_delete!
      remaining_visit = removed_visit == survivor_visit ? duplicate_visit : survivor_visit
      expect(user.visits.active).not_to include(removed_visit)

      merge_places

      expect(response).to have_http_status(:ok)
      expect(Place.exists?(duplicate.id)).to be(false)
      expect(remaining_visit.reload.place_id).to eq(survivor.id)
      expect(user.visits.active).to contain_exactly(remaining_visit)
    end
  end

  def flash_alert
    Nokogiri::HTML(response.body).at_css('#flash-messages [role="alert"]')
  end

  def linked_visit_ids(alert)
    alert.css('a[href]').map { |link| Rack::Utils.parse_query(URI(link['href']).query)['visit_id'].to_i }
  end

  it 'links the visits after an HTML redirect, in an alert that stays until it is closed' do
    post merge_place_path(survivor), params: { duplicate_place_id: duplicate.id }
    follow_redirect!

    expect(linked_visit_ids(flash_alert)).to eq([survivor_visit.id, duplicate_visit.id])
    expect(flash_alert['data-removals-timeout-value']).to eq('0')
  end

  it 'links the visits when the places are merged from the duplicates page' do
    post bulk_merge_places_path(view: 'duplicates'),
         params: { place_ids: [survivor.id, duplicate.id], survivor_id: survivor.id }
    follow_redirect!

    expect(linked_visit_ids(flash_alert)).to eq([survivor_visit.id, duplicate_visit.id])
  end

  it 'leaves deleted and declined visits out of the list' do
    [{ deleted_at: Time.current }, { status: :declined }].each.with_index(1) do |hidden, day|
      create(:visit, user:, place: survivor, started_at: started_at + day.days)
      create(:visit, user:, place: duplicate, started_at: started_at + day.days, **hidden)
    end

    merge_places

    alert = Nokogiri::HTML.fragment(response.body).at_css('[role="alert"]')
    expect(linked_visit_ids(alert)).to eq([survivor_visit.id, duplicate_visit.id])
  end

  it 'lists the first five pairs and counts the rest' do
    (1..6).each do |day|
      [survivor, duplicate].each { |place| create(:visit, user:, place:, started_at: started_at + day.days) }
    end

    post merge_place_path(survivor), params: { duplicate_place_id: duplicate.id }
    follow_redirect!

    expect(flash_alert.css('li').size).to eq(5)
    expect(linked_visit_ids(flash_alert).uniq.size).to eq(10)
    expect(flash_alert.text).to include('More pairs not shown here: 2')
  end

  it 'shows no count of further pairs when every pair is listed' do
    merge_places

    expect(response.body).not_to include('More pairs')
  end

  context 'when the visit falls on another day in the time zone of the user' do
    let(:started_at) { Time.utc(2026, 9, 1, 22, 30) }

    before { user.update!(settings: user.settings.merge('timezone' => 'Asia/Tokyo')) }

    it 'links to the day on which the timeline shows the visit' do
      merge_places

      links = Nokogiri::HTML.fragment(response.body).css('[role="alert"] a[href]')
      date = Rack::Utils.parse_query(URI(links.first['href']).query)['date']
      expect(date).to eq('2026-09-02')

      get map_timeline_feeds_path(start_at: "#{date}T00:00:00", end_at: "#{date}T23:59:59")
      expect(response.body).to include("visit_entry_#{survivor_visit.id}", "visit_entry_#{duplicate_visit.id}")
    end
  end
end
