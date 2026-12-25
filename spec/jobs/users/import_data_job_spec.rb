# frozen_string_literal: true

require 'rails_helper'
require 'zip'

RSpec.describe Users::ImportDataJob, type: :job do
  let(:user) { create(:user) }
  let(:import) { create(:import, user:, source: :user_data_archive, name: 'backup.zip') }

  def attach_archive
    io = Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry('data.json')
      zip.write({ points: [] }.to_json)
    end
    io.rewind
    import.file.attach(io:, filename: import.name, content_type: 'application/zip')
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

    described_class.perform_now(import.id)

    expect(import.reload).to have_attributes(status: 'completed', processed: 0, raw_points: 0, points_count: 0)
    expect(user.notifications.where(kind: :error)).not_to exist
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
    after { user.destroy! }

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
