# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/api/v1/tracks/:track_id/segments', type: :request do
  let(:user) { create(:user) }
  let(:headers) { { 'Authorization' => "Bearer #{user.api_key}" } }
  let(:track) { create(:track, user: user, dominant_mode: :cycling) }
  let!(:first_segment) do
    create(:track_segment, :anchored, track: track, transportation_mode: :cycling,
           start_at: Time.zone.parse('2025-01-01 10:00'), end_at: Time.zone.parse('2025-01-01 10:20'),
           distance: 5000, duration: 1200)
  end
  let!(:second_segment) do
    create(:track_segment, :anchored, track: track, transportation_mode: :walking,
           start_at: Time.zone.parse('2025-01-01 10:20'), end_at: Time.zone.parse('2025-01-01 10:25'),
           distance: 300, duration: 300)
  end

  def json
    JSON.parse(response.body)
  end

  describe 'GET /api/v1/tracks/:track_id/segments' do
    it 'returns the segments in order with the enabled modes' do
      get api_v1_track_segments_url(track), headers: headers

      expect(response).to have_http_status(:ok)
      expect(json['track_id']).to eq(track.id)
      expect(json['dominant_mode']).to eq('cycling')
      expect(json['enabled_modes']).to match_array(Track::TRANSPORTATION_MODES.keys.map(&:to_s))
      expect(json['segments'].pluck('id')).to eq([first_segment.id, second_segment.id])
      expect(json['segments'].first).to include(
        'transportation_mode' => 'cycling',
        'distance' => 5000,
        'duration' => 1200,
        'source' => 'inferred',
        'corrected_at' => nil,
        'manually_corrected' => false
      )
      expect(Time.zone.parse(json['segments'].first['start_at'])).to eq(first_segment.start_at)
      expect(Time.zone.parse(json['segments'].first['end_at'])).to eq(first_segment.end_at)
    end

    it 'lists only the modes the user has enabled' do
      user.settings['enabled_transportation_modes'] = %w[walking cycling driving]
      user.save!

      get api_v1_track_segments_url(track), headers: headers

      expect(json['enabled_modes']).to eq(%w[walking cycling driving])
    end

    it 'returns 404 for another user track' do
      other_track = create(:track, user: create(:user))

      get api_v1_track_segments_url(other_track), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it 'returns 401 without an API key' do
      get api_v1_track_segments_url(track)

      expect(response).to have_http_status(:unauthorized)
    end

    context 'when user is on lite plan' do
      let(:old_track) { create(:track, user: user, start_at: 13.months.ago, end_at: 13.months.ago + 1.hour) }

      before do
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
        # update_column bypasses the activate callback that resets plan to :pro
        user.update_column(:plan, User.plans[:lite])
      end

      it 'returns the segments of a track inside the data window' do
        get api_v1_track_segments_url(track), headers: headers

        expect(response).to have_http_status(:ok)
        expect(json['segments'].pluck('id')).to eq([first_segment.id, second_segment.id])
      end

      it 'returns 404 for a track older than the data window' do
        create(:track_segment, :anchored, track: old_track)

        get api_v1_track_segments_url(old_track), headers: headers

        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe 'PATCH /api/v1/tracks/:track_id/segments/:id' do
    it 'applies a mode override and returns the updated track' do
      patch api_v1_track_segment_url(track, first_segment),
            params: { transportation_mode: 'driving' }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(json['segment']).to include(
        'id' => first_segment.id,
        'transportation_mode' => 'driving',
        'source' => 'user',
        'manually_corrected' => true
      )
      expect(json['segment']['corrected_at']).to be_present
      expect(json['dominant_mode']).to eq('driving')
      expect(json['segments'].pluck('transportation_mode')).to eq(%w[driving walking])
      expect(first_segment.reload.transportation_mode).to eq('driving')
      expect(track.reload.dominant_mode).to eq('driving')
    end

    it 'returns 422 mode_not_enabled for a mode outside the allowlist' do
      user.settings['enabled_transportation_modes'] = %w[walking cycling]
      user.save!

      patch api_v1_track_segment_url(track, first_segment),
            params: { transportation_mode: 'driving' }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(json['error']).to eq('mode_not_enabled')
      expect(json['enabled_modes']).to eq(%w[walking cycling])
      expect(first_segment.reload.transportation_mode).to eq('cycling')
    end

    it 'returns 422 mode_not_enabled for an unknown mode' do
      patch api_v1_track_segment_url(track, first_segment),
            params: { transportation_mode: 'hovercraft' }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(json['error']).to eq('mode_not_enabled')
    end

    it 'returns 400 when neither a mode nor reset is given' do
      patch api_v1_track_segment_url(track, first_segment), params: {}, headers: headers, as: :json

      expect(response).to have_http_status(:bad_request)
      expect(json['error']).to eq('missing_parameter')
    end

    it 'returns 400 when both a mode and reset are given, leaving the correction alone' do
      first_segment.update!(transportation_mode: 'driving', corrected_at: 1.day.ago, source: 'user')

      patch api_v1_track_segment_url(track, first_segment),
            params: { transportation_mode: 'walking', reset: true }, headers: headers, as: :json

      expect(response).to have_http_status(:bad_request)
      expect(json['error']).to eq('conflicting_parameters')
      expect(first_segment.reload.transportation_mode).to eq('driving')
      expect(first_segment.corrected_at).to be_present
    end

    it 'applies the mode when reset is false' do
      patch api_v1_track_segment_url(track, first_segment),
            params: { transportation_mode: 'driving', reset: false }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(first_segment.reload.transportation_mode).to eq('driving')
    end

    context 'when resetting a track with recorded points' do
      before do
        base_ts = 2.hours.ago.to_i
        30.times do |i|
          create(:point, track: track, user: user, lonlat: "POINT(#{i * 0.001} 0)", timestamp: base_ts + (i * 60))
        end
        first_segment.update!(transportation_mode: 'driving', corrected_at: 1.day.ago, source: 'user')
        track.update!(dominant_mode: :driving)
      end

      it 'replaces the corrected segment with freshly detected segments' do
        patch api_v1_track_segment_url(track, first_segment),
              params: { reset: true }, headers: headers, as: :json

        expect(response).to have_http_status(:ok)
        expect(json['segment']).to be_nil
        expect(TrackSegment.exists?(first_segment.id)).to be(false)

        regenerated = track.track_segments.order(:start_at, :start_index)
        expect(regenerated).to be_present
        expect(regenerated.pluck(:source)).not_to include('user')
        expect(json['segments'].pluck('id')).to eq(regenerated.pluck(:id))
        expect(json['segments'].pluck('manually_corrected')).to all(be(false))
        expect(json['dominant_mode']).to eq(track.reload.dominant_mode)
        expect(json['dominant_mode']).not_to eq('driving')
      end
    end

    it 'returns 422 reprocess_failed when re-detection fails' do
      first_segment.update!(transportation_mode: 'driving', corrected_at: 1.day.ago, source: 'user')
      allow(TransportationModes::FeatureExtractor).to receive(:call).and_raise(ActiveRecord::StatementInvalid)
      allow(ExceptionReporter).to receive(:call)

      patch api_v1_track_segment_url(track, first_segment),
            params: { reset: true }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(json['error']).to eq('reprocess_failed')
      expect(first_segment.reload.corrected_at).to be_present
    end

    it 'returns 404 for a segment of another user' do
      other_track = create(:track, user: create(:user))
      other_segment = create(:track_segment, track: other_track)

      patch api_v1_track_segment_url(other_track, other_segment),
            params: { transportation_mode: 'driving' }, headers: headers, as: :json

      expect(response).to have_http_status(:not_found)
      expect(other_segment.reload.transportation_mode).to eq('driving')
    end

    it 'returns 404 for another user segment addressed through an own track' do
      other_segment = create(:track_segment, track: create(:track, user: create(:user)), transportation_mode: :walking)

      patch api_v1_track_segment_url(track, other_segment),
            params: { transportation_mode: 'driving' }, headers: headers, as: :json

      expect(response).to have_http_status(:not_found)
      expect(other_segment.reload.transportation_mode).to eq('walking')
    end

    it 'prevents inactive accounts from editing segments' do
      user.update!(status: :inactive)
      patch api_v1_track_segment_url(track, first_segment),
            params: { transportation_mode: 'driving' }, headers: headers, as: :json

      expect(response).to have_http_status(:unauthorized)
      expect(first_segment.reload.transportation_mode).to eq('cycling')
    end

    context 'when user is on lite plan' do
      before do
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
        # update_column bypasses the activate callback that resets plan to :pro
        user.update_column(:plan, User.plans[:lite])
      end

      it 'returns 403 write_api_restricted and leaves the segment alone' do
        patch api_v1_track_segment_url(track, first_segment),
              params: { transportation_mode: 'driving' }, headers: headers, as: :json

        expect(response).to have_http_status(:forbidden)
        expect(json['error']).to eq('write_api_restricted')
        expect(first_segment.reload.transportation_mode).to eq('cycling')
      end

      it 'returns 403 write_api_restricted for a track older than the data window' do
        old_track = create(:track, user: user, start_at: 13.months.ago, end_at: 13.months.ago + 1.hour)
        old_segment = create(:track_segment, :anchored, track: old_track, transportation_mode: :cycling)

        patch api_v1_track_segment_url(old_track, old_segment),
              params: { transportation_mode: 'driving' }, headers: headers, as: :json

        expect(response).to have_http_status(:forbidden)
        expect(json['error']).to eq('write_api_restricted')
        expect(old_segment.reload.transportation_mode).to eq('cycling')
      end
    end
  end
end
