# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/api/v1/notes', type: :request do
  let(:user) { create(:user) }
  let(:headers) { { 'Authorization' => "Bearer #{user.api_key}" } }

  describe 'GET /index' do
    let!(:note) { create(:note, user: user, noted_at: Time.current) }

    it 'renders a successful response' do
      get api_v1_notes_url, headers: headers
      expect(response).to be_successful
    end

    it 'returns notes for the current user' do
      get api_v1_notes_url, headers: headers
      json = JSON.parse(response.body)
      expect(json.length).to eq(1)
      expect(json.first['id']).to eq(note.id)
    end

    context 'with filtering params' do
      let(:trip) { create(:trip, user: user) }
      let!(:trip_note) do
        create(:note, user: user, attachable: trip,
                      noted_at: trip.started_at.to_date.to_datetime.noon)
      end

      it 'filters by attachable_type' do
        get api_v1_notes_url, headers: headers, params: { attachable_type: 'Trip' }
        json = JSON.parse(response.body)
        expect(json.length).to eq(1)
        expect(json.first['id']).to eq(trip_note.id)
      end

      it 'filters standalone notes' do
        get api_v1_notes_url, headers: headers, params: { standalone: 'true' }
        json = JSON.parse(response.body)
        expect(json.length).to eq(1)
        expect(json.first['id']).to eq(note.id)
      end
    end

    it 'returns 401 without auth' do
      get api_v1_notes_url
      expect(response).to have_http_status(:unauthorized)
    end

    context 'with map read params' do
      let!(:note) do
        create(:note, user: user, body: 'Berlin', noted_at: Time.utc(2025, 5, 3, 12),
                      latitude: 52.52, longitude: 13.40)
      end
      let!(:lisbon) do
        create(:note, user: user, body: 'Lisbon', noted_at: Time.utc(2025, 6, 10, 12),
                      latitude: 38.72, longitude: -9.14)
      end

      def bodies(params)
        get api_v1_notes_url, headers: headers, params: params
        JSON.parse(response.body).pluck('body')
      end

      it 'filters by the moment the note describes' do
        expect(bodies(start_at: '2025-05-01T00:00:00Z', end_at: '2025-05-31T23:59:59Z')).to eq(['Berlin'])
      end

      it 'filters by bounding box' do
        expect(bodies(min_lon: -10, min_lat: 38, max_lon: -9, max_lat: 39)).to eq(['Lisbon'])
      end

      it 'ignores an incomplete bounding box' do
        expect(bodies(min_lon: -10, min_lat: 38)).to contain_exactly('Berlin', 'Lisbon')
      end

      it 'paginates when a page is requested' do
        expect(bodies(page: 2, per_page: 1)).to eq(['Berlin'])
        expect(response.headers['X-Current-Page']).to eq('2')
        expect(response.headers['X-Total-Pages']).to eq('2')
      end
    end

    it 'reports the day of a map note in the user timezone' do
      user.update!(settings: user.settings.merge('timezone' => 'Asia/Tokyo'))
      note.update!(noted_at: Time.utc(2025, 5, 3, 16, 30), latitude: 35.68, longitude: 139.76)

      get api_v1_notes_url, headers: headers

      expect(JSON.parse(response.body).first['date']).to eq('2025-05-04')
    end

    it 'returns notes older than the Lite data window' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      user.update!(plan: :lite)
      note.update!(noted_at: 3.years.ago)

      get api_v1_notes_url, headers: headers

      expect(JSON.parse(response.body).pluck('id')).to eq([note.id])
    end
  end

  describe 'GET /show' do
    let(:note) { create(:note, user: user, noted_at: Time.current) }

    it 'renders a successful response' do
      get api_v1_note_url(note), headers: headers
      expect(response).to be_successful
    end

    it 'returns the note' do
      get api_v1_note_url(note), headers: headers
      json = JSON.parse(response.body)
      expect(json['id']).to eq(note.id)
    end

    it 'returns 404 for another user note' do
      other_note = create(:note, noted_at: Time.current)
      get api_v1_note_url(other_note), headers: headers
      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'POST /create' do
    context 'with valid parameters' do
      let(:valid_params) do
        { note: { body: 'A test note', noted_at: Time.current.iso8601 } }
      end

      it 'creates a new Note' do
        expect do
          post api_v1_notes_url, headers: headers, params: valid_params
        end.to change(Note, :count).by(1)
      end

      it 'returns created status' do
        post api_v1_notes_url, headers: headers, params: valid_params
        expect(response).to have_http_status(:created)
      end
    end

    context 'with attachable' do
      let(:trip) { create(:trip, user: user) }

      it 'creates a note attached to a trip' do
        params = {
          note: {
            body: 'Trip note',
            noted_at: trip.started_at.to_date.to_datetime.noon.iso8601,
            attachable_type: 'Trip',
            attachable_id: trip.id
          }
        }

        expect do
          post api_v1_notes_url, headers: headers, params: params
        end.to change(Note, :count).by(1)

        expect(response).to have_http_status(:created)
      end
    end

    context 'with cross-user attachable' do
      let(:other_user) { create(:user) }
      let(:other_trip) { create(:trip, user: other_user) }

      it 'returns the same rejection for occupied, empty, out-of-range and missing trip days' do
        day = other_trip.started_at.utc.to_date.to_datetime.noon
        create(:note, user: other_user, attachable: other_trip, noted_at: day)
        cases = [[other_trip.id, day], [other_trip.id, day + 1.day],
                 [other_trip.id, day - 1.day], [-1, day]]

        errors = cases.map do |id, time|
          attributes = { body: 'Note', noted_at: time.iso8601, attachable_type: 'Trip', attachable_id: id }
          expect do
            post api_v1_notes_url, headers: headers, params: { note: attributes }, as: :json
          end.not_to change(Note, :count)
          expect(response).to have_http_status(:unprocessable_content)
          response.parsed_body.fetch('errors')
        end
        expect(errors.uniq).to eq([['Attachable must belong to the same user']])
      end

      %i[area visit place].each do |type|
        it "does not report occupied days on another user's #{type}" do
          record = create(type, user: other_user)
          note = create(:note, user: other_user, attachable: record)
          attributes = { body: 'Note', noted_at: note.noted_at.iso8601,
                         attachable_type: record.class.name, attachable_id: record.id }

          post api_v1_notes_url, headers: headers, params: { note: attributes }, as: :json

          expect(response).to have_http_status(:unprocessable_content)
          expect(response.parsed_body['errors']).to eq(['Attachable must belong to the same user'])
        end
      end
    end

    context 'with invalid parameters' do
      it 'returns 422 when noted_at is missing' do
        post api_v1_notes_url, headers: headers, params: { note: { body: 'No date' } }
        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  describe 'PATCH /update' do
    let(:note) { create(:note, user: user, body: 'Original', noted_at: Time.current) }

    it 'checks ownership before validating a partial reassignment' do
      trip = create(:trip, user: user)
      note.update!(attachable: trip, noted_at: trip.started_at)
      other = create(:trip, started_at: trip.started_at + 1.month, ended_at: trip.ended_at + 1.month)

      patch api_v1_note_url(note), headers: headers, params: { note: { attachable_id: other.id } }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['errors']).to eq(['Attachable must belong to the same user'])
      expect(note.reload.attachable).to eq(trip)
    end

    context 'with valid parameters' do
      it 'updates the note' do
        patch api_v1_note_url(note), headers: headers,
                                     params: { note: { body: 'Updated' } }
        expect(response).to have_http_status(:ok)
        json = JSON.parse(response.body)
        expect(json['body']).to eq('Updated')
      end
    end

    context 'with invalid parameters' do
      it 'returns 422' do
        patch api_v1_note_url(note), headers: headers,
                                     params: { note: { noted_at: nil } }
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    context 'with another user note' do
      let(:other_note) { create(:note, noted_at: Time.current) }

      it 'returns 404' do
        patch api_v1_note_url(other_note), headers: headers,
                                           params: { note: { body: 'Hijack' } }
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe 'DELETE /destroy' do
    let!(:note) { create(:note, user: user, noted_at: Time.current) }

    it 'destroys the note' do
      expect do
        delete api_v1_note_url(note), headers: headers
      end.to change(Note, :count).by(-1)
    end

    it 'returns ok status' do
      delete api_v1_note_url(note), headers: headers
      expect(response).to have_http_status(:ok)
    end

    context 'with another user note' do
      let!(:other_note) { create(:note, noted_at: Time.current) }

      it 'returns 404' do
        expect do
          delete api_v1_note_url(other_note), headers: headers
        end.not_to change(Note, :count)

        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe 'POST /create with invalid attachable_type' do
    it 'rejects an invalid attachable_type' do
      params = {
        note: {
          body: 'Sneaky note',
          noted_at: Time.current.iso8601,
          attachable_type: 'User',
          attachable_id: user.id
        }
      }

      expect do
        post api_v1_notes_url, headers: headers, params: params
      end.not_to change(Note, :count)

      expect(response).to have_http_status(:unprocessable_content)
    end
  end
end
