# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Visit duration after editing its times', type: :request do
  let(:user) { create(:user) }
  let(:place) do
    create(:place, user: user, name: 'Synthetic ocean waypoint', latitude: -40.0, longitude: -140.0)
  end
  let(:visit) do
    create(:visit, user: user, place: place, status: :confirmed,
                   started_at: Time.iso8601('2026-01-15T08:49:00Z'),
                   ended_at: Time.iso8601('2026-01-15T10:49:00Z'), duration: 120)
  end
  let(:headers) { { 'Authorization' => "Bearer #{user.api_key}" } }

  [
    [:ended_at, '2026-01-15T19:50:00Z', 661],
    [:started_at, '2026-01-15T09:19:00Z', 90]
  ].each do |attribute, timestamp, expected_minutes|
    it "recalculates the stored and returned duration when #{attribute} changes" do
      patch "/api/v1/visits/#{visit.id}",
            params: { visit: { attribute => timestamp } }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      visit.reload
      expect(visit.public_send(attribute)).to eq(Time.iso8601(timestamp))

      aggregate_failures do
        expect(visit.duration).to eq(expected_minutes)
        expect(response.parsed_body['duration']).to eq(expected_minutes)
      end
    end
  end
end
