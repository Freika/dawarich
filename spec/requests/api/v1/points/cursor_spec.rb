# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Point cursors', type: :request do
  let(:user) { create(:user) }
  let(:query) { { api_key: user.api_key, cursor: 'start', per_page: 2 } }
  let!(:rows) { create_list(:point, 5, user:, timestamp: 1.day.ago.to_i) }

  %w[asc desc].each do |direction|
    [true, false].each do |slim|
      it "reads tied timestamps exactly once in #{direction} order with slim=#{slim}" do
        params = query.merge(order: direction, slim:)
        ids = 3.times.flat_map do |page|
          get(api_v1_points_path, params:)
          expect(response).to have_http_status(:ok)
          expect(response.headers['X-Current-Page']).to eq((page + 1).to_s)
          expect(response.headers['X-Total-Pages']).to eq('3')
          params[:cursor] = response.headers['X-Next-Cursor']
          response.parsed_body.pluck('id')
        end
        expect(params[:cursor]).to be_nil
        expected = rows.map(&:id)
        expect(ids).to eq(direction == 'asc' ? expected : expected.reverse)
      end
    end
  end

  it 'continues a fixed range across unrelated months and refreshes the cursor when its revision changes' do
    time = Time.utc(2021, 7, 5)
    create_list(:point, 3, user:, timestamp: time.to_i)
    params = query.merge(start_at: time.iso8601, end_at: (time + 1.day).iso8601)
    get(api_v1_points_path, params:)
    token = response.headers.fetch('X-Next-Cursor')
    etag = response.headers.fetch('ETag')

    create(:point, user:, timestamp: Time.utc(2021, 12, 1).to_i)
    get api_v1_points_path, params: params.merge(cursor: token)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.size).to eq(1)

    # Even outside the day, a write to the same revision month changes the signature.
    create(:point, user:, timestamp: (time + 2.days).to_i)
    get(api_v1_points_path, params:, headers: { 'If-None-Match' => etag })
    expect(response).to have_http_status(:ok)
    expect(response.headers.fetch('X-Next-Cursor')).not_to eq(token)
  end

  it 'rejects a changed scope, mixed pagination, malformed tokens and a modified history' do
    get api_v1_points_path, params: query
    token = response.headers.fetch('X-Next-Cursor')
    [{ order: 'asc' }, { import_id: 3 }, { page: 2 }, { cursor: 'invalid' }].each do |change|
      get api_v1_points_path, params: query.merge(cursor: token).merge(change)
      expect(response).to have_http_status(:bad_request)
    end

    rows.first.touch
    get api_v1_points_path, params: query.merge(cursor: token)
    expect(response).to have_http_status(:bad_request)
  end
end
