# frozen_string_literal: true

require 'rails_helper'
require 'zip'

RSpec.describe Users::ImportDataJob, type: :job do
  let(:user) { create(:user) }
  let(:import) { create(:import, user:, source: :user_data_archive, name: 'backup.zip') }

  def attach_archive(archive = import, points: [])
    io = Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry('data.json')
      zip.write({ points: }.to_json)
    end
    io.rewind
    archive.file.attach(io:, filename: archive.name, content_type: 'application/zip')
  end

  it 'is queued in the imports queue' do
    expect(described_class.queue_name).to eq('imports')
  end

  it 'starts processing inside the shared lock and timestamps each new attempt' do
    attach_archive
    import.update!(status: :failed, processing_started_at: 1.day.ago, error_message: 'old error')
    expect(Users::DataLock).to receive(:with_shared).with(user.id).ordered.and_call_original
    expect(Users::ImportData).to receive(:new).with(user, anything).ordered.and_wrap_original do |method, *args|
      expect(import.reload).to have_attributes(status: 'processing', error_message: nil)
      expect(import.processing_started_at).to be_within(1.second).of(Time.current)
      method.call(*args)
    end

    described_class.perform_now(import.id, retry_failed: true)

    expect(import.reload).to have_attributes(status: 'completed', processed: 0, raw_points: 0, points_count: 0)
    expect(user.notifications.where(kind: :error)).not_to exist
  end

  it 'does not revalidate the accepted upload when the account changes before processing' do
    attach_archive
    import.file.blob.update_column(:byte_size, 12.megabytes)
    user.update!(status: :trial)

    described_class.perform_now(import.id)

    expect(import.reload).to be_completed
    expect(import.processing_started_at).to be_present
  end

  it 'skips an archive deleted while waiting for the shared lock' do
    allow(Users::DataLock).to receive(:with_shared) do |_, &block|
      import.destroy!
      block.call
    end
    expect(Users::ImportData).not_to receive(:new)

    described_class.perform_now(import.id)
  end

  it 'skips soft-deleted owners' do
    import_id = import.id
    user.mark_as_deleted!

    expect { described_class.perform_now(import_id) }.not_to change(Notification, :count)
    expect(import.reload).to be_created
  end

  it 'ignores missing imports' do
    expect { described_class.perform_now(-1) }.not_to change(Notification, :count)
  end

  %i[processing completed deleting].each do |status|
    it "does not restart a #{status} archive" do
      import.update!(status:)
      expect(Users::ImportData).not_to receive(:new)

      expect { described_class.perform_now(import.id) }.not_to(change { import.reload.updated_at })
    end
  end

  it 'reports a download error, records it and notifies the owner once' do
    attach_archive
    import.file.blob.delete
    expect(ExceptionReporter).to receive(:call).with(instance_of(ActiveStorage::FileNotFoundError),
                                                     "Import job failed for user #{user.id}")

    expect { described_class.perform_now(import.id) }.to raise_error(ActiveStorage::FileNotFoundError)

    expect(import.reload).to be_failed
    expect(import.error_message).to be_present
    expect(user.notifications.where(kind: :error).sole.content).to include(import.error_message)
  end

  context 'with concurrent workers', :non_transactional do
    include RevisionLockHelpers
    include ActiveSupport::Testing::TimeHelpers

    after { user.destroy! }

    it 'counts both archives when the first restore commits during the second' do
      attach_archive(points: [{ timestamp: 1_735_689_600, lonlat: 'POINT(2 1)' }])
      other = create(:import, user:, source: :user_data_archive, name: 'other.zip')
      attach_archive(other, points: [{ timestamp: 1_735_689_601, tracker_id: 'bike', lonlat: 'POINT(4 3)' }])
      pid = Queue.new
      worker = nil

      User.transaction do
        described_class.perform_now(import.id)
        worker = in_thread do |connection|
          pid << backend_pid(connection)
          described_class.perform_now(other.id)
        end
        wait_for_lock_wait(Timeout.timeout(5) { pid.pop })
      end
      worker.value

      expect([import.reload, other.reload]).to all(have_attributes(status: 'completed', processed: 1))
      expect(user.points.count).to eq(2)
      expect(user.reload.points_count).to eq(2)
    ensure
      worker&.join(5)
    end

    [true, false].each do |enabled|
      it "keeps a live restore running past the recovery timeout with advisory_locks=#{enabled}" do
        config = ActiveRecord::Base.connection_pool.db_config
        allow(config).to receive(:configuration_hash)
          .and_return(config.configuration_hash.merge(advisory_locks: enabled))

        attach_archive(points: [{ timestamp: 1_735_689_600, lonlat: 'POINT(2 1)' }])
        allow(Users::ImportData).to receive(:new).and_wrap_original do |method, *args|
          travel 7.hours do
            in_thread { StaleJobsRecoveryJob.perform_now }.value
            expect(import.reload).to be_processing
          end
          method.call(*args)
        end

        described_class.perform_now(import.id)

        expect(import.reload).to be_completed
        expect(user.points.count).to eq(1)
        expect(user.notifications.where(kind: :error)).not_to exist
      end
    end

    it 'allows only one restore and blocks exclusive access until the worker returns' do
      attach_archive
      id = import.id
      user_id = user.id
      expect(Users::ImportData).to receive(:new).once.and_wrap_original do |method, *args|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            expect { Users::DataLock.with_exclusive(user_id) { nil } }.to raise_error(Users::DataLock::Busy)
            described_class.perform_now(id)
          end
        end.value
        method.call(*args)
      end

      described_class.perform_now(id)

      expect(import.reload).to be_completed
      expect(user.notifications.where(kind: :info).count).to eq(1)
      expect(Thread.new { Users::DataLock.with_exclusive(user_id) { true } }.value).to be(true)
    end
  end
end
