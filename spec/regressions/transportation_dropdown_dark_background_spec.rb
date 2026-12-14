# frozen_string_literal: true

require 'rails_helper'
require 'crass'

RSpec.describe 'Transportation dropdown background in the dark timeline', type: :request do
  let(:user) { create(:user, theme: 'dark') }
  let(:started_at) { Time.utc(2026, 11, 20, 12) }
  let(:track) do
    create(:track, user: user, start_at: started_at, end_at: started_at + 600,
                   original_path: 'LINESTRING(-140 -50, -139.99 -49.99)',
                   duration: 600, distance: 2000, dominant_mode: :cycling)
  end
  let!(:segment) do
    create(:track_segment, :cycling, track: track, start_at: started_at,
                                    end_at: started_at + 600, duration: 600, distance: 2000)
  end

  # Inspect the shipped type/class rules rather than require a particular CSS
  # class or fix. Chromium uses the select's background for its native popup,
  # even when the closed select is transparent over the leg label. The last
  # matching rule wins here: source order stands in for the cascade, which
  # holds while every candidate is a single type or class selector.
  def background_for(control)
    selectors = ['select'] + control['class'].split.map { |name| ".#{name}" }
    css = %w[tailwind application].map do |name|
      Rails.application.assets.find_asset("#{name}.css").source
    end.join("\n")

    Crass.parse(css).filter_map do |rule|
      next unless rule[:node] == :style_rule
      next unless (rule[:selector][:value].split(',').map(&:strip) & selectors).any?

      rule[:children].select do |child|
        child[:node] == :property && child[:name] == 'background-color'
      end.last&.fetch(:value)
    end.last
  end

  it 'does not give the light-text transportation options a white popup background' do
    sign_in user

    get map_v2_path
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css('html')['data-theme']).to eq('dawarich-dark')

    get track_segments_path(track)
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)

    %w[leg-mode-select segment-mode-select].each do |testid|
      control = page.at_css("select[data-testid='#{testid}-#{segment.id}']")
      expect(control).to be_present, "#{testid} is not rendered"
      expect(control.css('option').map { |option| option['value'] }).to include('walking', 'cycling')

      background = background_for(control)
      expect(background).to include('--b1'),
                            "#{testid} inherits light text but its popup background is #{background.inspect}"
    end
  end
end
