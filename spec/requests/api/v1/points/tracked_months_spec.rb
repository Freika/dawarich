# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Points::TrackedMonths', type: :request do
  describe 'GET /index' do
    let(:user) { create(:user) }

    it 'returns tracked months' do
      get "/api/v1/points/tracked_months?api_key=#{user.api_key}"

      expect(response).to have_http_status(:ok)
    end

    it 'includes months from points posted after tracked months were first read empty' do
      get "/api/v1/points/tracked_months?api_key=#{user.api_key}"
      expect(response.parsed_body).to eq([])

      post "/api/v1/points?api_key=#{user.api_key}",
           params: {
             locations: [
               {
                 type: 'Feature',
                 geometry: { type: 'Point', coordinates: [8.5417, 47.3769] },
                 properties: { timestamp: '2026-12-01T12:00:00Z' }
               }
             ]
           },
           as: :json
      expect(response).to have_http_status(:ok)

      get "/api/v1/points/tracked_months?api_key=#{user.api_key}"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([{ 'year' => 2026, 'months' => ['Dec'] }])
    end
  end
end
