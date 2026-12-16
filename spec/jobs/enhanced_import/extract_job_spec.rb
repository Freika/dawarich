# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EnhancedImport::ExtractJob do
  include ActiveJob::TestHelper

  let(:user) { create(:user) }
  let(:import) { create(:import, user: user, source: :google_phone_takeout) }

  describe 'track generation after an import' do
    let(:timeline) do
      { semanticSegments: [{
        startTime: '2024-01-15T00:10:00Z', endTime: '2024-01-15T00:13:00Z',
        activity: {
          start: { latLng: '20.0°, 20.030°' }, end: { latLng: '20.0°, 20.039°' }, distanceMeters: 1000,
          topCandidate: { type: 'WALKING', probability: 0.9 }
        }
      }] }.to_json
    end
    let(:import) { create(:import, user: user, source: :google_phone_takeout) }

    before do
      import.file.attach(io: StringIO.new(timeline), filename: 'Timeline.json', content_type: 'application/json')
      Imports::Create.new(user, import).call
    end

    it 'keeps the source classification and only then generates tracks for leftover points' do
      expect(Tracks::ParallelGeneratorJob).not_to have_been_enqueued

      described_class.perform_now(import.id)

      track = user.tracks.sole
      expect(track.import_id).to eq(import.id)
      expect(track.dominant_mode).to eq('walking')
      expect(Tracks::ParallelGeneratorJob).to have_been_enqueued
        .with(user.id, hash_including(mode: :bulk, untracked_only: true)).once
    end

    it 'still generates tracks when the extraction fails' do
      allow_any_instance_of(EnhancedImport::Translator).to receive(:translate).and_raise('boom')
      allow(ExceptionReporter).to receive(:call)

      expect { described_class.new.perform(import.id) }.to raise_error(/boom/)

      expect(Tracks::ParallelGeneratorJob).to have_been_enqueued.once
    end
  end

  describe 'state transitions' do
    it 'marks the import as completed with zero counts when no items are emitted' do
      allow_any_instance_of(EnhancedImport::Translator).to receive(:translate) { |&_block| }

      described_class.new.perform(import.id)

      expect(import.reload.additional_data_extraction_status).to eq('completed')
      expect(import.extraction_counts).to eq({})
      expect(import.additional_data_extraction['started_at']).to be_present
      expect(import.additional_data_extraction['completed_at']).to be_present
    end

    it 'marks the import as failed and re-raises when the translator blows up' do
      allow_any_instance_of(EnhancedImport::Translator).to receive(:translate).and_raise('boom')
      allow(ExceptionReporter).to receive(:call)

      expect { described_class.new.perform(import.id) }.to raise_error(/boom/)

      expect(import.reload.additional_data_extraction_status).to eq('failed')
      expect(import.extraction_error_message).to eq('boom')
      expect(ExceptionReporter).to have_received(:call).with(instance_of(RuntimeError))
    end

    {
      google_phone_takeout: '{"semanticSegments": [{"startTime": "2024-01-01T00:00:00Z"},',
      google_semantic_history: '{"timelineObjects": [{"placeVisit": {}},'
    }.each do |source, truncated_json|
      it "marks a malformed #{source} file as failed without reporting, retrying or echoing the file" do
        malformed_import = create(:import, user: user, source: source)
        malformed_import.file.attach(
          io: StringIO.new(truncated_json),
          filename: 'Timeline.json',
          content_type: 'application/json'
        )
        allow(ExceptionReporter).to receive(:call)

        expect { described_class.new.perform(malformed_import.id) }.not_to raise_error

        expect(malformed_import.reload.additional_data_extraction_status).to eq('failed')
        expect(malformed_import.extraction_error_message)
          .to eq(I18n.t('jobs.enhanced_import.extract_job.invalid_json'))
        expect(ExceptionReporter).not_to have_received(:call)
      end
    end

    it 'stores the invalid JSON message in the user locale' do
      user.update!(settings: user.settings.merge('locale' => 'de'))
      import.file.attach(io: StringIO.new('{"semanticSegments": ['), filename: 'Timeline.json')

      described_class.new.perform(import.id)

      expect(import.reload.extraction_error_message)
        .to eq(I18n.t('jobs.enhanced_import.extract_job.invalid_json', locale: :de))
    end

    it 'retries transient deadlocks without failing the import or reporting the first attempt' do
      allow_any_instance_of(EnhancedImport::Translator).to receive(:translate)
        .and_raise(ActiveRecord::Deadlocked, 'deadlock detected')
      allow(ExceptionReporter).to receive(:call)

      expect do
        described_class.perform_now(import.id)
      end.to have_enqueued_job(described_class).with(import.id)

      expect(import.reload.additional_data_extraction_status).to eq('running')
      expect(ExceptionReporter).not_to have_received(:call)
    end

    it 'marks the import failed and reports after deadlock retries are exhausted' do
      allow_any_instance_of(EnhancedImport::Translator).to receive(:translate)
        .and_raise(ActiveRecord::Deadlocked, 'deadlock detected')
      allow(ExceptionReporter).to receive(:call)

      job = described_class.new(import.id)
      job.exception_executions = { '[ActiveRecord::Deadlocked]' => 2 }

      expect { job.perform_now }.not_to have_enqueued_job(described_class)

      expect(import.reload.additional_data_extraction_status).to eq('failed')
      expect(import.extraction_error_message).to eq('deadlock detected')
      expect(ExceptionReporter).to have_received(:call).with(instance_of(ActiveRecord::Deadlocked))
    end

    it 'returns silently for an unsupported source' do
      kml_import = create(:import, user: user, source: :kml)
      expect { described_class.new.perform(kml_import.id) }.not_to raise_error
      expect(kml_import.reload.additional_data_extraction_status).not_to eq('running')
    end

    it 'returns silently when the import has been deleted' do
      expect { described_class.new.perform(0) }.not_to raise_error
    end
  end
end
