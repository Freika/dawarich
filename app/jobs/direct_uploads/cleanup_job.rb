# frozen_string_literal: true

class DirectUploads::CleanupJob < ApplicationJob
  queue_as :low_priority

  def perform(blob_id, key)
    ActiveStorage::Blob.unattached.find_by(id: blob_id, key:)&.purge
  end
end
