# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'The current pagination page stands out in the dark theme', type: :request do
  let(:user) { create(:user, theme: 'dark') }

  it 'highlights page 2 and announces it as current in both Trips pagers' do
    create_list(:trip, 13, user:, name: 'Synthetic ocean trip',
                           path: 'LINESTRING(-150 -40, -149.99 -40.01)',
                           skip_calculation_enqueue: true)
    sign_in user

    get trips_path(page: 2)

    expect(response).to be_successful
    document = Nokogiri::HTML(response.body)
    expect(document.at_css('html')['data-theme']).to eq('dawarich-dark')
    pagers = document.css('#trips [role="navigation"].join')
    expect(pagers.size).to eq(2)

    pagers.each do |pager|
      numbered_links = pager.css('a.join-item.btn').select { |link| link.text.strip.match?(/\A\d+\z/) }
      expect(numbered_links.map { |link| link.text.strip }).to eq(%w[1 3])
      expect(pager.css('button.join-item.btn').map { |button| button.text.strip }).to eq(['2'])

      aggregate_failures 'current page has a distinct color and an accessible current-page marker' do
        expect(pager.css('.join-item.btn.btn-primary.btn-active').map { |item| item.text.strip }).to eq(['2'])
        expect(pager.css('[aria-current="page"]').map { |item| item.text.strip }).to eq(['2'])
      end
    end
  end
end
