# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/api/v1/trips', type: :request do
  let(:user) { create(:user) }
  let(:headers) { { 'Authorization' => "Bearer #{user.api_key}" } }

  it 'prevents inactive accounts from editing or deleting trips' do
    trip = create(:trip, user: user, name: 'Original')
    user.update!(status: :inactive)
    patch api_v1_trip_path(trip), headers: headers, params: { trip: { name: 'Changed' } }, as: :json
    expect(response).to have_http_status(:unauthorized)
    expect(trip.reload.name).to eq('Original')

    delete api_v1_trip_path(trip), headers: headers
    expect(response).to have_http_status(:unauthorized)
    expect(user.trips).to exist(trip.id)
  end

  context 'with a create-only API plan' do
    before do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      user.update!(plan: :lite)
    end

    it 'does not edit or delete an existing trip' do
      trip = create(:trip, user: user, name: 'Original')
      patch api_v1_trip_path(trip), headers: headers, params: { trip: { name: 'Changed' } }, as: :json
      expect(response).to have_http_status(:forbidden)
      expect(trip.reload.name).to eq('Original')

      delete api_v1_trip_path(trip), headers: headers
      expect(response).to have_http_status(:forbidden)
      expect(user.trips).to exist(trip.id)
    end
  end

  describe 'GET /index' do
    let!(:trip) { create(:trip, user: user) }
    let!(:other_trip) { create(:trip) }

    it 'returns trips for the current user only' do
      get api_v1_trips_url, headers: headers

      expect(response).to be_successful
      json = JSON.parse(response.body)
      expect(json.map { _1['id'] }).to eq([trip.id])
      expect(json.first).to include('name' => trip.name, 'distance_meters' => trip.distance)
      expect(json.first).not_to have_key('path')
    end

    it 'filters by date range' do
      create(:trip, user: user, started_at: 1.year.ago, ended_at: 1.year.ago + 2.days)

      get api_v1_trips_url, headers: headers,
                            params: { start_at: '2024-11-01T00:00:00Z', end_at: '2024-11-30T00:00:00Z' }

      json = JSON.parse(response.body)
      expect(json.map { _1['id'] }).to eq([trip.id])
    end

    it 'returns 422 for an unparseable date' do
      get api_v1_trips_url, headers: headers, params: { start_at: 'not-a-date' }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'treats a non-positive per_page as 1' do
      create(:trip, user: user)

      get api_v1_trips_url, headers: headers, params: { page: 1, per_page: 0 }

      expect(JSON.parse(response.body).length).to eq(1)
      expect(response.headers['X-Total-Pages']).to eq('2')
    end

    it 'paginates when page is given' do
      create(:trip, user: user)

      get api_v1_trips_url, headers: headers, params: { page: 1, per_page: 1 }

      expect(JSON.parse(response.body).length).to eq(1)
      expect(response.headers['X-Total-Count']).to eq('2')
      expect(response.headers['X-Total-Pages']).to eq('2')
    end

    it 'returns 401 without auth' do
      get api_v1_trips_url
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'GET /show' do
    let(:trip) { create(:trip, user: user) }

    it 'returns the trip without its stored path' do
      get api_v1_trip_url(trip), headers: headers

      expect(response).to be_successful
      json = JSON.parse(response.body)
      expect(json['id']).to eq(trip.id)
      expect(json['description']).to eq(trip.description.to_plain_text)
      expect(json).not_to have_key('path')
    end

    it 'returns null for both description fields when the trip has none' do
      trip = create(:trip, user: user, description: nil)

      get api_v1_trip_url(trip), headers: headers

      expect(JSON.parse(response.body)).to include('description' => nil, 'description_html' => nil)
    end

    it 'sanitizes the description HTML the way the trip page does' do
      trip.update!(description: '<div>Day <strong>one</strong><script>alert(1)</script></div>')

      get api_v1_trip_url(trip), headers: headers

      html = JSON.parse(response.body)['description_html']
      expect(html).to include('<strong>one</strong>')
      expect(html).not_to include('<script')
    end

    it 'names each visited country once, like the trip page' do
      trip.update_columns(visited_countries: ['Serbia', 'Republic of Serbia', 'Montenegro'])

      get api_v1_trip_url(trip), headers: headers

      expect(JSON.parse(response.body)['visited_countries']).to eq(['Republic of Serbia', 'Montenegro'])
    end

    it 'returns 404 for another user trip' do
      get api_v1_trip_url(create(:trip)), headers: headers
      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'POST /create' do
    let(:valid_params) do
      {
        trip: {
          name: 'Summer in Italy',
          started_at: '2025-07-01T08:00:00Z',
          ended_at: '2025-07-14T20:00:00Z',
          description: 'Rome, Florence and Venice'
        }
      }
    end

    it 'creates a trip and enqueues calculation' do
      expect do
        post api_v1_trips_url, params: valid_params, headers: headers, as: :json
      end.to change(user.trips, :count).by(1).and have_enqueued_job(Trips::CalculateAllJob)

      expect(response).to have_http_status(:created)
      json = JSON.parse(response.body)
      expect(json['name']).to eq('Summer in Italy')
      expect(json['description']).to eq('Rome, Florence and Venice')
    end

    it 'returns 422 for invalid params' do
      post api_v1_trips_url, headers: headers, as: :json,
                             params: { trip: valid_params[:trip].merge(ended_at: '2025-06-01T00:00:00Z') }

      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)['errors']).to be_present
    end

    it 'returns 401 for an inactive user' do
      user.update!(status: :inactive)

      post api_v1_trips_url, params: valid_params, headers: headers, as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'PATCH /update' do
    let(:trip) { create(:trip, user: user) }

    it 'updates the trip' do
      patch api_v1_trip_url(trip), headers: headers, as: :json,
                                   params: { trip: { name: 'Renamed', description: 'New text' } }

      expect(response).to be_successful
      expect(trip.reload.name).to eq('Renamed')
      expect(trip.description.to_plain_text).to eq('New text')
    end

    it 'keeps an edited Detected Trip from being replaced by detection' do
      detected = create(:trip, user: user, origin: :detected)

      patch api_v1_trip_url(detected), headers: headers, as: :json, params: { trip: { name: 'Portugal with Anna' } }

      expect(response).to be_successful
      expect(detected.reload.user_edited_at).to be_present
      expect(user.trips.replaceable_by_detection).not_to include(detected)
    end

    it 'returns 422 for invalid params' do
      patch api_v1_trip_url(trip), headers: headers, as: :json, params: { trip: { name: '' } }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'returns 404 for another user trip' do
      patch api_v1_trip_url(create(:trip)), headers: headers, as: :json, params: { trip: { name: 'x' } }

      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'DELETE /destroy' do
    let!(:trip) { create(:trip, user: user) }

    it 'deletes the trip' do
      expect do
        delete api_v1_trip_url(trip), headers: headers
      end.to change(Trip, :count).by(-1)

      expect(response).to be_successful
      expect(JSON.parse(response.body)['message']).to eq(I18n.t('controllers.trips.trip_was_successfully_destroyed'))
    end

    it 'dismisses the period when a Detected Trip is deleted' do
      detected = create(:trip, user: user, origin: :detected, started_at: 2.months.ago, ended_at: 1.month.ago)

      expect { delete api_v1_trip_url(detected), headers: headers }
        .to change(user.trip_detection_dismissals, :count).by(1)
      expect(Trip.exists?(detected.id)).to be(false)
    end

    it 'returns 404 for another user trip' do
      other = create(:trip)

      expect do
        delete api_v1_trip_url(other), headers: headers
      end.not_to change(Trip, :count)

      expect(response).to have_http_status(:not_found)
    end
  end
end
