# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Hiding possible duplicate places', type: :request do
  let(:user) { create(:user) }
  let!(:places) { create_list(:place, 2, user:) }

  before { sign_in user }

  def page
    get places_path(view: 'duplicates')
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def hide(group)
    form = group.at_css('form:has([data-testid="hide-duplicate-group"])')
    expect(form).to be_present
    post form['action'], params: { group_key: form.at_css('input[name="group_key"]')['value'] }
    expect(response).to have_http_status(:see_other)
  end

  it 'hides the whole group across reloads without merging and can restore it' do
    initial = page.at_css('[data-testid="duplicate-cluster"]')
    hide(initial)
    hide(initial)

    expect(page.css('[data-testid="duplicate-cluster"]')).to be_empty
    hidden = page.at_css('[data-testid="hidden-duplicates"]')
    expect(hidden.text).to include(*places.map(&:name))
    expect(hidden.css('a').map { |link| link['href'] }).to match_array(places.map { |place| place_path(place) })
    expect(user.places.reload.ids).to match_array(places.map(&:id))
    expect(user.place_duplicate_dismissals.count).to eq(1)

    delete hidden.at_css('form')['action']
    expect(response).to have_http_status(:see_other)
    expect(page.css('[data-testid="duplicate-cluster"]').size).to eq(1)
  end

  it 'shows a changed group and ignores a stale hide request' do
    old = page.at_css('[data-testid="duplicate-cluster"]')
    hide(old)
    extra = create(:place, user:)
    hide(old)

    expect(page.css('[data-duplicate-card]').size).to eq(3)
    expect(page.at_css('[data-testid="hidden-duplicates"]')).to be_nil

    extra.destroy!
    expect(page.css('[data-testid="duplicate-cluster"]')).to be_empty
    expect(page.at_css('[data-testid="hidden-duplicates"]')).to be_present
  end

  it 'can restore just one of two groups' do
    create_list(:place, 2, user:, latitude: 10, longitude: 10)
    page.css('[data-testid="duplicate-cluster"]').each { |cluster| hide(cluster) }
    hidden = page.css('[data-testid="hidden-duplicates"] form')
    expect(hidden.size).to eq(2)
    delete hidden.last['action']
    expect(page.css('[data-testid="duplicate-cluster"]').size).to eq(1)
    expect(page.css('[data-testid="hidden-duplicates"] form').size).to eq(1)
  end

  it 'rejects foreign groups and cannot restore another user’s dismissal' do
    hide(page.at_css('[data-testid="duplicate-cluster"]'))
    other = create(:user)
    sign_in other
    dismissal = user.place_duplicate_dismissals.sole
    post place_duplicate_dismissals_path, params: { group_key: dismissal.group_key }
    expect(other.place_duplicate_dismissals).to be_empty
    delete place_duplicate_dismissal_path(dismissal)
    expect(user.place_duplicate_dismissals.reload).to contain_exactly(dismissal)
  end
end
