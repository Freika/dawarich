# frozen_string_literal: true

# Apply the guard to the engine's own endpoint, including Action Text uploads.
# Signed downloads and the storage provider's upload protocol stay unchanged.
Rails.application.config.to_prepare do
  ActiveStorage::DirectUploadsController.prepend(DirectUploadProtection)
end
