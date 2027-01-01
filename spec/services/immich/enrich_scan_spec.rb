# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Immich::EnrichScan do
  describe '#call' do
    let(:user) do
      create(:user, settings: { 'immich_url' => 'http://immich.app', 'immich_api_key' => '123456' })
    end

    let(:tolerance) { 1800 } # 30 minutes
    let(:start_date) { '2024-01-15' }
    let(:end_date) { '2024-01-16' }

    subject(:service) do
      described_class.new(user, start_date:, end_date:, tolerance:)
    end

    # Photo at 10:23 WITHOUT geodata
    let(:photo_without_geodata) do
      {
        'id' => 'asset-no-geo-1',
        'originalFileName' => 'IMG_4521.jpg',
        'localDateTime' => '2024-01-15T10:23:00.000Z',
        'exifInfo' => {
          'dateTimeOriginal' => '2024-01-15T10:23:00.000Z',
          'latitude' => nil,
          'longitude' => nil
        }
      }
    end

    # Photo at 10:45 WITHOUT geodata (zero coords)
    let(:photo_zero_coords) do
      {
        'id' => 'asset-zero-geo',
        'originalFileName' => 'IMG_4522.jpg',
        'localDateTime' => '2024-01-15T10:45:00.000Z',
        'exifInfo' => {
          'dateTimeOriginal' => '2024-01-15T10:45:00.000Z',
          'latitude' => 0,
          'longitude' => 0
        }
      }
    end

    # Photo WITH geodata (should be excluded)
    let(:photo_with_geodata) do
      {
        'id' => 'asset-with-geo',
        'originalFileName' => 'IMG_4523.jpg',
        'localDateTime' => '2024-01-15T11:00:00.000Z',
        'exifInfo' => {
          'dateTimeOriginal' => '2024-01-15T11:00:00.000Z',
          'latitude' => 52.52,
          'longitude' => 13.405
        }
      }
    end

    let(:immich_response_body) do
      {
        'assets' => {
          'total' => 3,
          'count' => 3,
          'items' => [photo_without_geodata, photo_zero_coords, photo_with_geodata]
        }
      }.to_json
    end

    let(:empty_page_body) do
      { 'assets' => { 'total' => 0, 'count' => 0, 'items' => [] } }.to_json
    end

    before do
      stub_request(:post, 'http://immich.app/api/search/metadata')
        .to_return(
          { status: 200, body: immich_response_body, headers: { 'content-type' => 'application/json' } },
          { status: 200, body: empty_page_body, headers: { 'content-type' => 'application/json' } }
        )
    end

    shared_examples 'a bounded scan' do
      it 'reports the limit instead of presenting partial results' do
        expect(service.call).to include(matches: [], total_matched: 0, error_code: 'limit_reached',
                                        error: I18n.t('services.immich.enrich_scan.limit_reached'))
      end
    end

    context 'when the fetch deadline expires' do
      before do
        allow(Timeout).to receive(:timeout).and_call_original
        allow(Timeout).to receive(:timeout).with(described_class::FETCH_TIMEOUT).and_raise(Timeout::Error)
      end

      include_examples 'a bounded scan'
    end

    context 'when a page exceeds the byte limit' do
      before { stub_const('Immich::EnrichScan::MAX_PAGE_BYTES', immich_response_body.bytesize - 1) }

      include_examples 'a bounded scan'
    end

    context 'when a provider sends more assets than requested' do
      before { stub_const('Immich::RequestPhotos::PAGE_SIZE', 2) }

      include_examples 'a bounded scan'
    end

    context 'when pagination does not finish within the page budget' do
      before { stub_const('Immich::EnrichScan::MAX_PAGES', 1) }

      include_examples 'a bounded scan'

      it 'accepts an explicit last page at the limit' do
        body = { assets: { items: [photo_without_geodata], nextPage: nil } }.to_json
        stub_request(:post, 'http://immich.app/api/search/metadata')
          .to_return(status: 200, body:, headers: { 'content-type' => 'application/json' })

        expect(service.call).to include(total_without_geodata: 1)
      end

      it 'makes no further requests' do
        service.call
        expect(WebMock).to have_requested(:post, 'http://immich.app/api/search/metadata').once
      end
    end

    context 'when photos without geodata match Dawarich points' do
      let!(:point_before) do
        create(:point, user:,
               latitude: 52.50, longitude: 13.40,
               lonlat: 'POINT(13.40 52.50)',
               timestamp: Time.utc(2024, 1, 15, 10, 20).to_i) # 10:20
      end

      let!(:point_after) do
        create(:point, user:,
               latitude: 52.54, longitude: 13.41,
               lonlat: 'POINT(13.41 52.54)',
               timestamp: Time.utc(2024, 1, 15, 10, 26).to_i) # 10:26
      end

      let!(:point_near_second) do
        create(:point, user:,
               latitude: 52.53, longitude: 13.42,
               lonlat: 'POINT(13.42 52.53)',
               timestamp: Time.utc(2024, 1, 15, 10, 44).to_i) # 10:44
      end

      context 'when the point budget is exceeded' do
        before { stub_const('Immich::EnrichScan::MAX_POINTS', 1) }

        include_examples 'a bounded scan'
      end

      context 'when the configured match limit is exceeded' do
        before do
          allow(ENV).to receive(:[]).and_call_original
          allow(ENV).to receive(:[]).with('IMMICH_ENRICH_MAX_MATCHES').and_return('1')
        end

        include_examples 'a bounded scan'
      end

      [nil, '', '0', '-1', 'invalid'].each do |value|
        it "uses the default match limit for #{value.inspect}" do
          stub_const('Immich::EnrichScan::DEFAULT_MAX_MATCHES', 1)
          allow(ENV).to receive(:[]).and_call_original
          allow(ENV).to receive(:[]).with('IMMICH_ENRICH_MAX_MATCHES').and_return(value)

          expect(service.call).to include(matches: [], error_code: 'limit_reached')
        end
      end

      it 'returns all matches when the configured limit is reached exactly' do
        stub_const('Immich::EnrichScan::DEFAULT_MAX_MATCHES', 1)
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('IMMICH_ENRICH_MAX_MATCHES').and_return('2')

        expect(service.call[:total_matched]).to eq(2)
      end

      it 'returns matches only for photos without geodata' do
        result = service.call
        asset_ids = result[:matches].map { |m| m[:immich_asset_id] }

        expect(asset_ids).to include('asset-no-geo-1', 'asset-zero-geo')
        expect(asset_ids).not_to include('asset-with-geo')
      end

      it 'returns total counts' do
        result = service.call

        expect(result[:total_without_geodata]).to eq(2)
        expect(result[:total_matched]).to eq(2)
      end

      it 'interpolates coordinates for first photo (bracketed by two points)' do
        result = service.call
        match = result[:matches].find { |m| m[:immich_asset_id] == 'asset-no-geo-1' }

        # Photo at 10:23, points at 10:20 and 10:26
        # fraction = 3/6 = 0.5
        # lat = 52.50 + (52.54 - 52.50) * 0.5 = 52.52
        # lon = 13.40 + (13.41 - 13.40) * 0.5 = 13.405
        expect(match[:latitude]).to be_within(0.01).of(52.52)
        expect(match[:longitude]).to be_within(0.01).of(13.405)
        expect(match[:match_method]).to eq('interpolated')
      end

      it 'uses nearest point for second photo (only one nearby)' do
        result = service.call
        match = result[:matches].find { |m| m[:immich_asset_id] == 'asset-zero-geo' }

        expect(match[:latitude]).to be_within(0.01).of(52.53)
        expect(match[:longitude]).to be_within(0.01).of(13.42)
        expect(match[:match_method]).to eq('nearest')
      end

      it 'includes metadata in each match' do
        result = service.call
        match = result[:matches].first

        expect(match).to include(
          :immich_asset_id, :filename, :photo_timestamp,
          :latitude, :longitude, :time_delta_seconds, :match_method
        )
      end

      it 'selects only fields required for temporal matching' do
        queries = []
        callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] }

        ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') { service.call }

        point_query = queries.find { |sql| sql.include?('FROM "points"') }
        expect(point_query).to include(
          '"points"."id"', '"points"."timestamp"', '"points"."lonlat"'
        )
        expect(point_query).not_to include('"points".*', 'raw_data', 'geodata', 'motion_data')
      end
    end

    context 'when a photo is bracketed by points across the pole' do
      let(:immich_response_body) do
        {
          'assets' => {
            'total' => 1,
            'count' => 1,
            'items' => [photo_without_geodata]
          }
        }.to_json
      end

      before do
        create(:point, user:,
               latitude: 80, longitude: -90,
               lonlat: 'POINT(-90 80)',
               timestamp: Time.utc(2024, 1, 15, 10, 20).to_i)
        create(:point, user:,
               latitude: 80, longitude: 90,
               lonlat: 'POINT(90 80)',
               timestamp: Time.utc(2024, 1, 15, 10, 26).to_i)
      end

      it 'interpolates along the great-circle route' do
        match = service.call[:matches].first

        expect(match[:latitude]).to be_within(0.01).of(90)
      end
    end

    context 'when a photo is bracketed by equivalent antimeridian points' do
      let(:immich_response_body) do
        {
          'assets' => {
            'total' => 1,
            'count' => 1,
            'items' => [photo_without_geodata]
          }
        }.to_json
      end

      before do
        create(:point, user:,
               latitude: 0, longitude: -180,
               lonlat: 'POINT(-180 0)',
               timestamp: Time.utc(2024, 1, 15, 10, 20).to_i)
        create(:point, user:,
               latitude: 0, longitude: 180,
               lonlat: 'POINT(180 0)',
               timestamp: Time.utc(2024, 1, 15, 10, 26).to_i)
      end

      it 'keeps the interpolated location on the antimeridian' do
        match = service.call[:matches].first

        expect(match[:longitude].abs).to be_within(0.01).of(180)
      end
    end

    context 'when a video timestamp marks the end of the recording' do
      let(:video_without_geodata) do
        {
          'id' => 'asset-video',
          'type' => 'VIDEO',
          'duration' => '0:10:00.000000',
          'originalFileName' => '20240115_102300.mp4',
          'fileCreatedAt' => '2024-01-15T10:33:00.000Z',
          'exifInfo' => { 'latitude' => nil, 'longitude' => nil }
        }
      end

      let(:immich_response_body) do
        { 'assets' => { 'total' => 1, 'count' => 1, 'items' => [video_without_geodata] } }.to_json
      end

      before do
        create(:point, user:,
               latitude: 52.50, longitude: 13.40,
               lonlat: 'POINT(13.40 52.50)',
               timestamp: Time.utc(2024, 1, 15, 10, 23).to_i)
        create(:point, user:,
               latitude: 52.60, longitude: 13.50,
               lonlat: 'POINT(13.50 52.60)',
               timestamp: Time.utc(2024, 1, 15, 10, 33).to_i)
      end

      it 'matches the location where the recording started' do
        match = service.call[:matches].first

        expect(match[:photo_timestamp]).to eq('2024-01-15T10:23:00Z')
        expect(match[:latitude]).to be_within(0.001).of(52.50)
        expect(match[:longitude]).to be_within(0.001).of(13.40)
      end
    end

    context 'when no Dawarich points exist in the time range' do
      it 'returns zero matches' do
        result = service.call

        expect(result[:total_without_geodata]).to eq(2)
        expect(result[:total_matched]).to eq(0)
        expect(result[:matches]).to be_empty
      end
    end

    context 'when points exist but outside tolerance' do
      let!(:distant_point) do
        create(:point, user:,
               latitude: 52.50, longitude: 13.40,
               lonlat: 'POINT(13.40 52.50)',
               timestamp: Time.utc(2024, 1, 15, 8, 0).to_i) # 08:00 - >2hr before photos
      end

      it 'does not match distant points' do
        result = service.call

        expect(result[:total_matched]).to eq(0)
      end
    end

    context 'when Immich returns no photos' do
      let(:immich_response_body) do
        { 'assets' => { 'total' => 0, 'count' => 0, 'items' => [] } }.to_json
      end

      it 'returns empty result' do
        result = service.call

        expect(result[:total_without_geodata]).to eq(0)
        expect(result[:total_matched]).to eq(0)
        expect(result[:matches]).to be_empty
      end
    end

    context 'when Immich API fails' do
      before do
        stub_request(:post, 'http://immich.app/api/search/metadata')
          .to_return(status: 500, body: 'Internal Server Error')
      end

      it 'returns error result' do
        result = service.call

        expect(result[:error]).to be_present
      end
    end

    context 'when Immich credentials are missing' do
      let(:user) { create(:user, settings: {}) }

      it 'returns error result' do
        result = service.call

        expect(result[:error]).to be_present
      end
    end
  end
end
