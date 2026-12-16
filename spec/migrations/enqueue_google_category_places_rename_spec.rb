# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261216120000_enqueue_google_category_places_rename.rb')

RSpec.describe EnqueueGoogleCategoryPlacesRename do
  include ActiveJob::TestHelper

  let(:migration) { described_class.new }

  it 'renames the imported places and keeps the rest, also when rolled back and replayed' do
    geodata = { 'external_place_id' => 'google:synthetic' }
    imported = create(:place, name: 'Unknown', geodata:)
    own = create(:place, name: 'Unknown')

    perform_enqueued_jobs(only: DataMigrations::RenameGoogleCategoryPlacesJob) do
      migration.migrate(:up)
      migration.migrate(:down)
      migration.migrate(:up)
    end

    expect(imported.reload.name).to eq(Place::DEFAULT_NAME)
    expect(own.reload.name).to eq('Unknown')
  end

  it 'queues the rename only once when the migration runs again' do
    expect do
      migration.migrate(:up)
      migration.migrate(:up)
    end.to have_enqueued_job(DataMigrations::RenameGoogleCategoryPlacesJob).exactly(:once)
  end

  it 'finishes when the job queue is unreachable and queues the rename on a rerun' do
    allow(DataMigrations::RenameGoogleCategoryPlacesJob)
      .to receive(:perform_later).and_raise(StandardError, 'Connection refused')
    allow(Rails.logger).to receive(:warn)

    expect { migration.migrate(:up) }.not_to raise_error
    expect(Rails.logger).to have_received(:warn).with(/DataMigrations::RenameGoogleCategoryPlacesJob\.perform_later/)

    allow(DataMigrations::RenameGoogleCategoryPlacesJob).to receive(:perform_later).and_call_original
    expect { described_class.new.migrate(:up) }.to have_enqueued_job(DataMigrations::RenameGoogleCategoryPlacesJob)
  end
end
