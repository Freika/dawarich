# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261225210000_repair_account_archive_imports')

RSpec.describe RepairAccountArchiveImports do
  include ActiveSupport::Testing::TimeHelpers

  let(:migration) { described_class.new }
  let(:uploaded_at) { 4.days.ago.change(usec: 0) }

  def upload(user: create(:user), at: uploaded_at, **attributes)
    travel_to(at) do
      blob = ActiveStorage::Blob.create_and_upload!(
        io: StringIO.new('synthetic'), filename: 'backup.zip', content_type: 'application/zip'
      )
      create(:import, user:, file: blob, source: :user_data_archive, **attributes)
    end
  end

  def success(archive, count: 1_100_123, at: archive.created_at + 1.hour, locale: :en)
    summary = "#{count} points, 4 visits, 5 places, 2 trips, 1 imports, 1 exports, 0 stats, " \
              '1 files restored, 0 notifications'
    travel_to(at) do
      title = I18n.t('services.users.import_data.data_import_completed', locale:)
      content = I18n.t('services.users.import_data.your_data_has_been_imported_successfully_summary', locale:, summary:)
      create(:notification, user: archive.user, kind: :info, title:, content:)
    end
  end

  def failure(archive)
    travel_to(archive.created_at + 2.hours) do
      content = 'Your data import failed with error: Unknown export format: neither manifest.json ' \
                'nor data.json found. Please check the archive format and try again.'
      create(:notification, user: archive.user, kind: :error, title: 'Data import failed', content:)
    end
  end

  it 'repairs only the upload and preserves points, original imports, user totals and notifications' do
    archive = upload
    user = archive.user
    original = create(:import, user:, source: :gpx, status: :completed)
    point = create(:point, user:, import: original)
    notice = success(archive, locale: :ru)
    notice.update!(read_at: Time.current)
    records = [user, point, original, notice]
    before = records.map { |record| record.reload.attributes }
    clear_enqueued_jobs

    expect { migration.up }.not_to have_enqueued_job

    expect(archive.reload).to have_attributes(status: 'completed', processed: 1_100_123, points_count: 1_100_123,
                                              raw_points: nil, doubles: nil, processing_started_at: nil)
    expect(records.map { |record| record.reload.attributes }).to eq(before)
    expect(user.points.count).to eq(1)
    expect(user.notifications.count).to eq(1)
  end

  it 'finishes a partial repair and keeps previous outcomes on rollback and replay' do
    completed = upload
    success(completed, count: 0, locale: :zh)
    migration.up
    expect(completed.reload).to have_attributes(status: 'completed', processed: 0)
    previous = completed.attributes

    failed = upload
    notice = failure(failed)
    migration.up
    expect(failed.reload).to have_attributes(status: 'failed', error_message: notice.content)
    previous_failure = failed.attributes
    clear_enqueued_jobs

    2.times { migration.down }
    2.times { migration.up }

    expect(completed.reload.attributes).to eq(previous)
    expect(failed.reload.attributes).to eq(previous_failure)
    expect(enqueued_jobs).to be_empty
  end

  it 'leaves missing, unrelated, copied, conflicting and ambiguous evidence alone' do
    missing = upload
    early = upload
    success(early, at: uploaded_at - 1.minute)
    late = upload
    success(late, at: uploaded_at + 2.days)
    copied = upload
    success(copied).update_column(:updated_at, 1.day.ago)
    conflicting = upload
    success(conflicting)
    failure(conflicting)
    first = upload
    second = upload(user: first.user, at: uploaded_at + 15.minutes)
    success(second)
    restored = upload(created_at: uploaded_at - 2.hours)
    success(restored, at: uploaded_at + 1.hour)
    overflow = upload
    success(overflow, count: 2_147_483_648)
    malformed = upload
    success(malformed, count: 'not a number')
    recent = upload(at: 3.hours.ago)
    success(recent)

    migration.up

    [missing, early, late, copied, conflicting, first, second, restored, overflow, malformed, recent].each do |archive|
      expect(archive.reload).to be_created
    end
  end

  it 'skips non-archives, existing results, in-progress rows and deleted accounts' do
    records = [
      upload(source: :gpx), upload(status: :processing), upload(status: :deleting), upload(status: :completed),
      upload(status: :failed), upload(processed: 11), upload(error_message: 'existing'), upload(demo: true),
      upload(processing_started_at: uploaded_at), upload
    ]
    records.each { |archive| success(archive) }
    records.last.user.mark_as_deleted!
    before = records.map { |record| record.reload.attributes }

    migration.up

    expect(records.map { |record| record.reload.attributes }).to eq(before)
  end

  context 'with separate database connections', :non_transactional do
    let(:archive) { upload }

    after { archive.user.destroy! }

    it 'skips a restore holding the shared user lock without waiting for it' do
      success(archive)

      Users::DataLock.with_shared(archive.user_id) do
        Thread.new { ActiveRecord::Base.connection_pool.with_connection { described_class.new.up } }.value
      end

      expect(archive.reload).to be_created
      migration.up
      expect(archive.reload).to be_completed
    end
  end
end
