# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Active Storage direct uploads', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:content) { '<gpx/>' }
  let(:attributes) do
    { filename: 'trip.gpx', content_type: 'application/octet-stream',
      checksum: Digest::MD5.base64digest(content), byte_size: content.bytesize }
  end

  def request_upload(**options)
    post rails_direct_uploads_path, params: { blob: attributes.merge(options) }, as: :json
  end

  it 'requires a signed-in user before allocating storage' do
    expect { request_upload }.not_to change(ActiveStorage::Blob, :count)
    expect(response).to have_http_status(:unauthorized)
  end

  it 'rejects an inactive account' do
    user.inactive!
    sign_in user
    expect { request_upload }.not_to change(ActiveStorage::Blob, :count)
    expect(response).to have_http_status(:forbidden)
  end

  it 'rejects accounts awaiting payment' do
    user.pending_payment!
    sign_in user
    expect { request_upload }.not_to change(ActiveStorage::Blob, :count)
    expect(response).to have_http_status(:forbidden)
  end

  %i[active trial].each do |status|
    it "rejects expired #{status} accounts before reserving quota" do
      user.update!(status: status, active_until: 1.day.ago)
      sign_in user
      expect(DirectUploads::Quota).not_to receive(:reserve)
      expect { request_upload }.not_to change(ActiveStorage::Blob, :count)
      expect(response).to have_http_status(:forbidden)
    end
  end

  it 'allows a self-hosted account without an expiry' do
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
    user.update!(active_until: nil)
    sign_in user
    request_upload
    expect(response).to have_http_status(:ok)
  end

  context 'with a signed-in user' do
    before { sign_in user }

    def upload_content
      expect(response).to have_http_status(:ok)
      blob = ActiveStorage::Blob.find_signed!(response.parsed_body.fetch('signed_id'))
      upload = response.parsed_body.fetch('direct_upload')
      put upload.fetch('url'), params: content, headers: upload.fetch('headers')
      expect(response).to have_http_status(:no_content)
      blob
    end

    it 'cleans up only the abandoned upload after a day' do
      existing = ActiveStorage::Blob.create_before_direct_upload!(**attributes)
      freeze_time do
        expect { request_upload }.to have_enqueued_job(DirectUploads::CleanupJob).at(1.day.from_now)
        blob = upload_content
        expect(blob.download).to eq(content)
        perform_enqueued_jobs(only: DirectUploads::CleanupJob)
        expect(ActiveStorage::Blob.exists?(blob.id)).to be(false)
        expect(blob.service.exist?(blob.key)).to be(false)
        expect(ActiveStorage::Blob.exists?(existing.id)).to be(true)
      end
    end

    it 'preserves an upload attached before cleanup runs' do
      request_upload
      blob = upload_content
      video = user.route_videos.create!(name: 'Route', file: blob)

      perform_enqueued_jobs(only: DirectUploads::CleanupJob)
      expect(video.reload.file.download).to eq(content)
    ensure
      video&.file&.purge
    end

    it 'reserves the declared byte size and rejects over-budget requests only for that user' do
      stub_const('DirectUploads::Quota::MAX_DAILY_BYTES', 10)
      request_upload(byte_size: 6)
      expect(response).to have_http_status(:ok)
      expect { request_upload(byte_size: 5) }.not_to change(ActiveStorage::Blob, :count)
      expect(response).to have_http_status(:too_many_requests)
      request_upload(byte_size: 4)
      expect(response).to have_http_status(:ok)

      sign_in create(:user)
      request_upload(byte_size: 10)
      expect(response).to have_http_status(:ok)
    end

    it 'limits the number of reservations and expires the quota' do
      stub_const('DirectUploads::Quota::MAX_DAILY_FILES', 1)
      request_upload
      expect(response).to have_http_status(:ok)
      expect { request_upload }.not_to change(ActiveStorage::Blob, :count)
      expect(response).to have_http_status(:too_many_requests)
      ttl = Sidekiq.redis { |redis| redis.ttl("direct-uploads:#{user.id}") }
      expect(ttl).to be_between(1, 1.day.to_i)
    end

    it 'refuses invalid sizes before creating a blob' do
      [nil, -1, 0, '10mb', 1.5].each do |size|
        expect { request_upload(byte_size: size) }.not_to change(ActiveStorage::Blob, :count)
        expect(response).to have_http_status(:bad_request)
      end
    end

    it 'rejects oversized uploads before issuing a storage URL' do
      limit = DirectUploads::Quota::MAX_FILE_BYTES
      expect { request_upload(byte_size: limit + 1) }.not_to change(ActiveStorage::Blob, :count)
      expect(response).to have_http_status(413)
    end
  end
end
