# frozen_string_literal: true

module DirectUploadProtection
  def create
    return head :unauthorized unless current_user
    return head :forbidden if current_user.inactive? || current_user.pending_payment?

    size = blob_args[:byte_size]
    return head :bad_request unless size.to_s.match?(/\A[1-9][0-9]{0,18}\z/)
    return head :content_too_large if size.to_i > DirectUploads::Quota::MAX_FILE_BYTES
    return head :too_many_requests unless DirectUploads::Quota.reserve(current_user.id, size.to_i)

    super
  end

  private

  # Only schedule blobs created by this endpoint. Other unattached blobs can
  # still be in use by background jobs or pre-existing installations.
  def direct_upload_json(blob)
    DirectUploads::CleanupJob.set(wait: 1.day).perform_later(blob.id, blob.key)
    super
  end
end
