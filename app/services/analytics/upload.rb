# frozen_string_literal: true

module Analytics
  # One upload: the imports created by one form submission or extracted from
  # one ZIP. They share archive_import_id; a single file is its own upload.
  # Rybbit links the funnel steps of an upload by its token, so they connect
  # across sessions without the database id leaving the app.
  module Upload
    def self.id_for(import)
      import.archive_import_id || import.id
    end

    def self.token(upload_id)
      OpenSSL::HMAC.hexdigest('SHA256', key, upload_id.to_s).first(16)
    end

    def self.imports(user_id, upload_id)
      Import.where(user_id:).where('imports.id = :id OR imports.archive_import_id = :id', id: upload_id)
    end

    def self.key
      @key ||= Rails.application.key_generator.generate_key('analytics upload token', 32)
    end
    private_class_method :key
  end
end
