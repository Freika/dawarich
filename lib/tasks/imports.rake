# frozen_string_literal: true

namespace :imports do
  desc 'Attach recognized inline GeoJSON and Google JSON imports from raw_data'

  task migrate_to_new_storage: :environment do
    # Each legacy JSON payload can be large. Keep only one in memory at a time.
    Import.where.missing(:file_attachment).where.not(raw_data: nil).find_each(batch_size: 1) do |import|
      import.migrate_to_new_storage
    rescue StandardError => e
      puts "Error migrating import #{import.id}: #{e.message}"
    end
  end
end
