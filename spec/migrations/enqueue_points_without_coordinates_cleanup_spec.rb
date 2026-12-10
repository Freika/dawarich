# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261210200000_enqueue_points_without_coordinates_cleanup.rb')

RSpec.describe EnqueuePointsWithoutCoordinatesCleanup do
  include ActiveJob::TestHelper

  let(:migration) { described_class.new }
  let(:user) { create(:user) }

  it 'deletes stored points without coordinates and keeps the rest, also when rolled back and replayed' do
    blank = create(:point, user:, timestamp: 1_700_000_000).tap { it.update_column(:lonlat, nil) }
    kept = create(:point, user:, timestamp: 1_700_000_100)

    perform_enqueued_jobs do
      migration.migrate(:up)
      migration.migrate(:down)
      migration.migrate(:up)
    end

    expect(Point.where(id: [blank.id, kept.id]).pluck(:id)).to eq([kept.id])
  end

  it 'queues the cleanup only once when the migration runs again' do
    expect do
      migration.migrate(:up)
      migration.migrate(:up)
    end.to have_enqueued_job(DataMigrations::DeletePointsWithoutCoordinatesJob).exactly(:once)
  end

  it 'queues the cleanup on a rerun after the job queue was unreachable, logging how to start it by hand' do
    allow(DataMigrations::DeletePointsWithoutCoordinatesJob)
      .to receive(:perform_later).and_raise(StandardError, 'Connection refused')
    allow(Rails.logger).to receive(:warn)

    expect { migration.migrate(:up) }.not_to raise_error
    expect(Rails.logger).to have_received(:warn).with(/DataMigrations::DeletePointsWithoutCoordinatesJob\.perform_later/)

    allow(DataMigrations::DeletePointsWithoutCoordinatesJob).to receive(:perform_later).and_call_original
    expect { described_class.new.migrate(:up) }.to have_enqueued_job(DataMigrations::DeletePointsWithoutCoordinatesJob)
  end

  it 'logs how to start the cleanup by hand when the enqueue is rejected without an error' do
    allow(DataMigrations::DeletePointsWithoutCoordinatesJob).to receive(:perform_later).and_return(false)
    allow(Rails.logger).to receive(:warn)

    expect { migration.migrate(:up) }.not_to raise_error
    expect(Rails.logger).to have_received(:warn).with(/DataMigrations::DeletePointsWithoutCoordinatesJob\.perform_later/)
  end
end
