# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Analytics::ImportOutcome do
  let(:user) { create(:user, :analytics_consented) }

  before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

  def import_with_points(status: :completed, **attrs)
    create(:import, user:, status:, **attrs).tap { |import| create(:point, user:, import:) }
  end

  context 'with a single-file import' do
    it 'records import_succeeded for the upload and enqueues its delivery when the import completed with points' do
      import = import_with_points

      expect { described_class.new(import).call }.to have_enqueued_job(Analytics::DeliverEventJob)

      event = AnalyticsEvent.sole
      expect(event).to be_event_import_succeeded
      expect(event).to have_attributes(user_id: user.id, upload_id: import.id)
      expect(event.properties).to eq('upload_id' => Analytics::Upload.token(import.id), 'result' => 'complete',
                                     'files' => 1)
    end

    it 'records import_failed with a no_points category when the import completed without points' do
      import = create(:import, user:, status: :completed)

      expect { described_class.new(import).call }.to have_enqueued_job(Analytics::DeliverEventJob)

      event = AnalyticsEvent.sole
      expect(event).to be_event_import_failed
      expect(event.properties).to eq('upload_id' => Analytics::Upload.token(import.id), 'category' => 'no_points',
                                     'files' => 1)
    end

    it 'records import_failed with an already_imported category when every point was a duplicate' do
      import = create(:import, user:, status: :completed, doubles: 12)

      described_class.new(import).call

      expect(AnalyticsEvent.sole.properties).to include('category' => 'already_imported')
    end

    it 'records import_failed with a format_error category when the file could not be read' do
      import = create(:import, user:, status: :failed, error_message: 'Unable to detect file format')

      described_class.new(import).call

      expect(AnalyticsEvent.sole.properties).to include('category' => 'format_error')
    end

    it 'records import_failed with a processing_error category for any other failure' do
      import = create(:import, user:, status: :failed, error_message: 'PG::ConnectionBad at 10.0.0.3')

      described_class.new(import).call

      expect(AnalyticsEvent.sole.properties).to include('category' => 'processing_error')
    end

    it 'never sends the error message or the file name' do
      import = create(:import, user:, name: 'secret-trip.gpx', status: :failed, error_message: 'boom in secret-trip')

      described_class.new(import).call

      expect(AnalyticsEvent.sole.properties.to_json).not_to include('secret')
    end

    it 'records nothing while the import is still processing' do
      import = create(:import, user:, status: :processing)

      expect { described_class.new(import).call }.not_to(change(AnalyticsEvent, :count))
    end

    it 'records nothing for the demo import' do
      import = import_with_points(demo: true)

      expect { described_class.new(import).call }.not_to(change(AnalyticsEvent, :count))
    end

    it 'records nothing for a user who has not allowed analytics' do
      user.update!(product_analytics_consent: nil)
      import = create(:import, user:, status: :failed)

      expect { described_class.new(import).call }.not_to(change(AnalyticsEvent, :count))
    end

    it 'records nothing on self-hosted instances' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
      import = create(:import, user:, status: :failed)

      expect { described_class.new(import).call }.not_to(change(AnalyticsEvent, :count))
    end

    it 'records the outcome once when the job runs again' do
      import = create(:import, user:, status: :failed)

      2.times { described_class.new(import).call }

      expect(AnalyticsEvent.count).to eq(1)
    end
  end

  context 'with the imports of one upload (a ZIP or several files)' do
    let(:archive_import_id) { 9_999 }

    it 'waits until every file of the upload has finished' do
      finished = import_with_points(archive_import_id:)
      create(:import, user:, status: :processing, archive_import_id:)

      expect { described_class.new(finished).call }.not_to(change(AnalyticsEvent, :count))
    end

    it 'records one complete result for the upload when all files completed' do
      first = import_with_points(archive_import_id:)
      second = create(:import, user:, status: :completed, archive_import_id:)

      described_class.new(first).call
      described_class.new(second).call

      expect(AnalyticsEvent.sole).to have_attributes(event: 'import_succeeded', upload_id: archive_import_id)
      expect(AnalyticsEvent.sole.properties).to include('result' => 'complete', 'files' => 2)
    end

    it 'records a partial success, not a failure, when some files failed' do
      import_with_points(archive_import_id:)
      failed = create(:import, user:, status: :failed, archive_import_id:)

      described_class.new(failed).call

      expect(AnalyticsEvent.sole).to be_event_import_succeeded
      expect(AnalyticsEvent.sole.properties).to include('result' => 'partial', 'files' => 2)
    end

    it 'records one import_failed for the upload when no file gave points' do
      first = create(:import, user:, status: :failed, archive_import_id:, error_message: 'Unable to parse JSON')
      second = create(:import, user:, status: :completed, archive_import_id:)

      described_class.new(first).call
      described_class.new(second).call

      expect(AnalyticsEvent.sole).to have_attributes(event: 'import_failed', upload_id: archive_import_id)
      expect(AnalyticsEvent.sole.properties).to include('category' => 'format_error', 'files' => 2)
    end
  end

  context 'with an archive that failed before its files were extracted' do
    {
      'Archive too large (max 100 bytes)' => 'archive_too_large',
      'Too many files in archive (max 2)' => 'too_many_files',
      Imports::ZipExtractor::NO_SUPPORTED_FILES => 'no_supported_files'
    }.each do |message, category|
      it "reports #{category}" do
        archive = create(:import, user:, status: :failed, error_message: message)

        described_class.new(archive).call

        expect(AnalyticsEvent.sole.properties).to include('category' => category)
      end
    end
  end

  it 'never raises, so a recording failure cannot fail the import' do
    import = import_with_points
    allow(AnalyticsEvent).to receive(:record).and_raise(ActiveRecord::ConnectionNotEstablished)

    expect { described_class.new(import).call }.not_to raise_error
  end
end
