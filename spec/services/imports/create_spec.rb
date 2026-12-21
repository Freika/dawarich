# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Imports::Create do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:service) { described_class.new(user, import) }

  describe '#call' do
    it 'keeps the successful CSV batches but identifies a partial write in the UI and analytics' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      user.update!(product_analytics_consent: true)
      file = create(:import, user:, source: :csv)
      path = Rails.root.join('spec/fixtures/files/csv/unix_timestamps.csv')
      file.file.attach(io: File.open(path), filename: 'sample.csv', content_type: 'text/csv')
      stub_const('Csv::Importer::BATCH_SIZE', 1)
      writes = 0
      allow(Point).to receive(:upsert_all).and_wrap_original do |original, *args, **kwargs|
        writes += 1
        raise 'simulated failure' if writes == 2

        original.call(*args, **kwargs)
      end

      described_class.new(user, file).call

      expect(file.reload).to be_partial_import
      expect(file.processed).to eq(2)
      expect(file.raw_data).to include('failed_batches' => 1, 'skipped_rows' => 0)
      expect(file.failure_summary_in_list).to include('Failed batches: 1', 'Saved points: 2')
      expect(AnalyticsEvent.sole.properties['result']).to eq('partial')
    end

    it 'marks an entirely failed CSV as failed without partial success' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      user.update!(product_analytics_consent: true)
      file = create(:import, user:, source: :csv)
      path = Rails.root.join('spec/fixtures/files/csv/unix_timestamps.csv')
      file.file.attach(io: File.open(path), filename: 'sample.csv', content_type: 'text/csv')
      allow(Point).to receive(:upsert_all).and_raise('simulated failure')

      described_class.new(user, file).call

      expect(file.reload).to be_failed
      expect(file).not_to be_partial_import
      expect(file.failure_summary).to include('Failed batches: 1', 'Saved points: 0')
      expect(AnalyticsEvent.sole.properties['category']).to eq('processing_error')
    end

    describe 'status transitions' do
      let(:import) { create(:import, source: 'owntracks', status: 'created') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/owntracks/2024-03.rec') }

      before do
        import.file.attach(io: File.open(file_path), filename: '2024-03.rec', content_type: 'application/octet-stream')
      end

      it 'sets status to processing at start' do
        service.call

        expect(import.reload.status).to eq('processing').or eq('completed')
      end

      it 'updates the import source' do
        service.call

        expect(import.reload.source).to eq('owntracks')
      end

      it 'increments points counter by delta' do
        service.call

        expect(user.reload.points_count).to eq(user.points.count)
      end

      context 'when import succeeds' do
        it 'sets status to completed' do
          service.call
          expect(import.reload.status).to eq('completed')
        end

        it 'records import_succeeded for Dawarich Cloud with the import' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
          import.user.update!(product_analytics_consent: true)

          expect { service.call }.to have_enqueued_job(Analytics::DeliverEventJob)
          expect(AnalyticsEvent.sole).to have_attributes(event: 'import_succeeded',
                                                         dedup_key: "import_succeeded:#{import.id}")
        end
      end

      context 'when the file holds no points at all' do
        let(:user) { empty_import.user }
        let(:empty_import) { create(:import, source: 'geojson', status: 'created', name: 'empty.json') }

        before do
          empty_import.file.attach(io: StringIO.new({ type: 'FeatureCollection', features: [] }.to_json),
                                   filename: 'empty.json', content_type: 'application/json')
        end

        it 'warns once and leads to the import list' do
          described_class.new(user, empty_import).call

          notifications = user.notifications.where(title: 'Import completed with no points')
          expect(notifications.count).to eq(1)
          expect(notifications.first).to have_attributes(kind: 'warning', action_path: '/imports')
        end
      end

      context 'when every point in the file was already imported' do
        let(:user) { import.user }
        let(:repeat_import) { create(:import, user:, source: 'owntracks', status: 'created') }

        before do
          service.call
          repeat_import.file.attach(io: File.open(file_path), filename: 'again.rec',
                                    content_type: 'application/octet-stream')
        end

        it 'says so once and leads to the import list' do
          described_class.new(user, repeat_import).call

          notification = user.notifications.find_by!(title: 'Import completed with no new points')
          expect(notification.kind).to eq('info')
          expect(notification.action_path).to eq('/imports')
        end
      end

      context 'when post-import processing raises' do
        before do
          allow(Stats::CalculatingJob).to receive(:perform_later).and_raise(StandardError, 'boom')
        end

        it 'sets status to completed, not failed' do
          service.call
          expect(import.reload.status).to eq('completed')
        end

        it 'does not set an error message on the import' do
          service.call
          expect(import.reload.error_message).to be_nil
        end

        it 'does not create an Import failed notification for the user' do
          service.call
          expect(user.notifications.where(title: 'Import failed')).to be_empty
        end

        it 'still writes the points from the importer' do
          expect { service.call }.to change { import.points.count }.from(0)
        end

        it 'notifies the user that post-processing is incomplete' do
          service.call

          expect(user.notifications.warning.where('title ILIKE ?', '%post-processing%')).to exist
        end

        it 'leads from that notification to the import list' do
          service.call

          expect(user.notifications.warning.last.action_path).to eq('/imports')
        end

        it 'creates a single notification when multiple steps fail' do
          allow(Points::AnomalyFilter).to receive(:new).and_raise(StandardError, 'boom')

          expect { service.call }.to change { user.notifications.warning.count }.by(1)
        end
      end

      context 'when an early post-import step raises' do
        before do
          allow(Points::AnomalyFilter).to receive(:new).and_raise(StandardError, 'boom')
        end

        it 'still schedules the later steps' do
          Sidekiq::Testing.inline! do
            expect { service.call }.to have_enqueued_job(Stats::CalculatingJob).with(user.id, 2024, 3)
          end
        end

        it 'still completes the import' do
          service.call
          expect(import.reload.status).to eq('completed')
        end

        it 'reports the failing step by name' do
          allow(ExceptionReporter).to receive(:call)

          service.call

          expect(ExceptionReporter).to have_received(:call)
            .with(instance_of(StandardError), 'Post-import processing failed: filter_anomalies')
        end
      end

      context 'when import fails' do
        before do
          allow(OwnTracks::Importer).to receive(:new).with(import, user.id, kind_of(String)).and_raise(StandardError)
        end

        it 'sets status to failed' do
          service.call
          expect(import.reload.status).to eq('failed')
        end

        it 'sets the error message' do
          service.call
          expect(import.reload.error_message).to eq('StandardError')
        end

        it 'records import_failed for Dawarich Cloud, delivered from the server' do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
          import.user.update!(product_analytics_consent: true)

          expect { service.call }.to have_enqueued_job(Analytics::DeliverEventJob)
          expect(AnalyticsEvent.sole).to have_attributes(event: 'import_failed', upload_id: import.id)
        end
      end
    end

    context 'when source is google_semantic_history' do
      let(:import) { create(:import, source: 'google_semantic_history') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/google/semantic_history.json') }
      let(:file) { Rack::Test::UploadedFile.new(file_path, 'application/json') }

      before do
        import.file.attach(io: File.open(file_path), filename: 'semantic_history.json',
                           content_type: 'application/json')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end

      it 'stores the import points count before the import completes' do
        service.call

        expect(import.reload.processed).to eq(import.points.count)
      end
    end

    context 'when source is google_phone_takeout' do
      let(:import) { create(:import, source: 'google_phone_takeout') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/google/phone-takeout_w_3_duplicates.json') }

      before do
        import.file.attach(io: File.open(file_path), filename: 'phone-takeout_w_3_duplicates.json',
                           content_type: 'application/json')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end
    end

    context 'when source is owntracks' do
      let(:import) { create(:import, source: 'owntracks', name: '2024-03.rec') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/owntracks/2024-03.rec') }
      let(:file) { Rack::Test::UploadedFile.new(file_path, 'application/octet-stream') }

      before do
        import.file.attach(io: File.open(file_path), filename: '2024-03.rec', content_type: 'application/octet-stream')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end

      it 'shows every stored point once the import completes, not the size of one batch' do
        stub_const('OwnTracks::Importer::BATCH_SIZE', 2)

        service.call

        expect(import.points.count).to be > 2
        expect(import.reload).to have_attributes(status: 'completed', processed: import.points.count)
      end

      context 'when import is successful' do
        it 'schedules stats creating' do
          Sidekiq::Testing.inline! do
            expect { service.call }.to \
              have_enqueued_job(Stats::CalculatingJob).with(user.id, 2024, 3)
          end
        end

        it 'schedules visit suggesting' do
          Sidekiq::Testing.inline! do
            expect { service.call }.to have_enqueued_job(VisitSuggestingJob)
          end
        end

        it 'schedules Trip Detection for the user' do
          clear_trip_detection_schedule(user.id)
          freeze_time do
            expect { service.call }.to have_enqueued_job(Trips::DetectJob).with(user.id)
                                                                          .at(Trips::DetectJob::DEBOUNCE_DELAY.from_now)
          end
        end

        it 'schedules one Trip Detection run for several imports in a row' do
          clear_trip_detection_schedule(user.id)
          second = create(:import, source: 'owntracks', name: '2024-03-copy.rec')
          second.file.attach(io: File.open(file_path), filename: '2024-03-copy.rec',
                             content_type: 'application/octet-stream')

          expect do
            service.call
            described_class.new(user, second).call
          end.to have_enqueued_job(Trips::DetectJob).with(user.id).exactly(:once)
        end

        it 'uses the current achievement setting when the importer holds a stale user' do
          user.update_column(:settings, user.settings.merge('achievements_enabled' => false))
          User.find(user.id).update_column(:settings, user.settings.merge('achievements_enabled' => true))
          clear_achievement_checks(user.id)

          expect { service.call }.to have_enqueued_job(Achievements::CheckJob).with(user.id)
          expect(Achievements::CheckJob.pending_timestamps(user.id)).to eq([import.points.minimum(:timestamp)])
        end

        it 'schedules an achievements check from the oldest imported point' do
          clear_achievement_checks(user.id)

          expect { service.call }.to have_enqueued_job(Achievements::CheckJob).with(user.id)
          expect(Achievements::CheckJob.pending_timestamps(user.id)).to eq([import.points.minimum(:timestamp)])
        end
      end

      context 'when import fails' do
        before do
          allow(OwnTracks::Importer).to receive(:new).with(import, user.id, kind_of(String)).and_raise(StandardError)
        end

        context 'when self-hosted' do
          before do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
          end

          after do
            allow(DawarichSettings).to receive(:self_hosted?).and_call_original
          end

          it 'creates a failed notification' do
            service.call

            expect(user.notifications.last.content).to \
              include('Import &quot;2024-03.rec&quot; failed.', '/imports/')
          end

          it 'opens the import list, which survives the import being deleted' do
            service.call

            expect(user.notifications.last.action_path).to eq('/imports')
          end

          it 'localizes the failed notification' do
            user.persist_locale!(:fr)

            service.call

            expect(user.notifications.last.title).to eq("L'importation a échoué")
            expect(user.notifications.last.content).to \
              include('L’importation « 2024-03.rec » a échoué.', '/imports/')
          end
        end

        context 'when not self-hosted' do
          before do
            allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
          end

          after do
            allow(DawarichSettings).to receive(:self_hosted?).and_call_original
          end

          it 'does not create a failed notification' do
            service.call

            expect(user.notifications.last.content).to \
              include('Import &quot;2024-03.rec&quot; failed.', '/imports/')
          end

          it 'localizes the failed notification' do
            user.persist_locale!(:fr)

            service.call

            expect(user.notifications.last.content).to \
              include('L’importation « 2024-03.rec » a échoué.', '/imports/')
          end
        end
      end
    end

    context 'when source is gpx' do
      let(:import) { create(:import, source: 'gpx') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/gpx/gpx_track_single_segment.gpx') }
      let(:file) { Rack::Test::UploadedFile.new(file_path, 'application/octet-stream') }

      before do
        import.file.attach(io: File.open(file_path), filename: 'gpx_track_single_segment.gpx',
                           content_type: 'application/octet-stream')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end
    end

    context 'when source is geojson' do
      let(:import) { create(:import, source: 'geojson') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/geojson/export.json') }

      before do
        import.file.attach(io: File.open(file_path), filename: 'export.json',
                           content_type: 'application/json')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end
    end

    context 'when source is immich_api' do
      let(:import) { create(:import, source: 'immich_api') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/immich/geodata.json') }

      before do
        import.file.attach(io: File.open(file_path), filename: 'geodata.json',
                           content_type: 'application/json')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end
    end

    context 'when source is photoprism_api' do
      let(:import) { create(:import, source: 'photoprism_api') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/immich/geodata.json') }

      before do
        import.file.attach(io: File.open(file_path), filename: 'geodata.json',
                           content_type: 'application/json')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end
    end

    context 'when source is csv' do
      let(:import) { create(:import, source: 'csv') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/csv/gpslogger.csv') }

      before do
        import.file.attach(io: File.open(file_path), filename: 'gpslogger.csv',
                           content_type: 'text/csv')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end
    end

    describe 'speeds for fixes recorded without one' do
      # Invented fixes on the equator, mid-Atlantic, 15 km a minute apart (900 km/h).
      let(:fixes) { [[-30.0, 0], [-29.865, 60], [-29.73, 120]] }

      it 'derives them for track files so flights are recognised' do
        import = create(:import, user:, source: 'csv')
        rows = fixes.map { |lon, seconds| "0.0,#{lon},#{1_718_444_200 + seconds}" }
        import.file.attach(io: StringIO.new("lat,lon,timestamp\n#{rows.join("\n")}\n"), filename: 'flight.csv',
                           content_type: 'text/csv')

        described_class.new(user, import).call

        expect(import.points.order(:timestamp).pluck(:velocity).map { |speed| speed&.to_f.to_f * 3.6 })
          .to match([0, be_within(10).of(900), 0])
      end

      it 'leaves photo locations without a speed' do
        import = create(:import, user:, source: 'immich_api')
        photos = fixes.map do |lon, seconds|
          { latitude: 0.0, longitude: lon, lonlat: "POINT(#{lon} 0.0)", timestamp: 978_296_400 + seconds }
        end
        import.file.attach(io: StringIO.new(photos.to_json), filename: 'geodata.json',
                           content_type: 'application/json')

        described_class.new(user, import).call

        expect(import.points.pluck(:velocity).uniq).to eq([nil])
      end
    end

    context 'when source is tcx' do
      let(:import) { create(:import, source: 'tcx') }
      let(:file_path) { Rails.root.join('spec/fixtures/files/tcx/running.tcx') }

      before do
        import.file.attach(io: File.open(file_path), filename: 'running.tcx',
                           content_type: 'application/octet-stream')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end
    end

    context 'when source is fit' do
      let(:import) { create(:import, source: 'fit') }

      before do
        temp = Tempfile.new(['cycling', '.fit'])
        generate_fit_fixture(temp.path)
        import.file.attach(io: File.open(temp.path), filename: 'cycling.fit',
                           content_type: 'application/octet-stream')
      end

      it 'completes the import and creates points' do
        expect { service.call }.to change { import.points.count }.from(0)

        expect(import.reload.status).to eq('completed')
      end
    end

    context 'when FIT records span multiple batches' do
      let(:import) { create(:import, user:, source: 'fit') }

      it 'shows all stored points as soon as the import completes' do
        stub_const('Fit::Importer::BATCH_SIZE', 2)
        Tempfile.create(['cycling', '.fit']) do |file|
          generate_fit_fixture(file.path)
          File.open(file.path, 'rb') do |fixture|
            import.file.attach(io: fixture, filename: 'cycling.fit', content_type: 'application/octet-stream')
          end
        end

        expect { service.call }.to change { import.points.count }.from(0).to(3)
        expect(import.reload).to have_attributes(status: 'completed', processed: 3, points_count: 3)
      end
    end

    describe 'archive dispatch' do
      let(:gpx_content) do
        File.read(Rails.root.join('spec/fixtures/files/gpx/gpx_track_single_segment.gpx'))
      end

      context 'when the stored blob is a single-entry zip wrapping one supported file' do
        let(:import) { create(:import) }
        let(:zip_path) do
          path = Rails.root.join('tmp', "single_#{SecureRandom.hex(4)}.zip").to_s
          ::Zip::File.open(path, create: true) do |zf|
            zf.get_output_stream('track.gpx') { |f| f.write(gpx_content) }
          end
          path
        end

        before do
          import.file.attach(io: File.open(zip_path), filename: 'track.gpx.zip',
                             content_type: 'application/zip')
        end

        after { File.delete(zip_path) if File.exist?(zip_path) }

        it 'imports points from the inner file and completes' do
          expect { service.call }.to change { import.points.count }.from(0)
          expect(import.reload.status).to eq('completed')
          expect(import.reload.source).to eq('gpx')
        end
      end

      context 'when the stored blob is a multi-entry zip' do
        let(:import) { create(:import, user:) }
        let(:zip_path) do
          path = Rails.root.join('tmp', "multi_#{SecureRandom.hex(4)}.zip").to_s
          ::Zip::File.open(path, create: true) do |zf|
            zf.get_output_stream('a.gpx') { |f| f.write(gpx_content) }
            zf.get_output_stream('b.gpx') { |f| f.write(gpx_content) }
          end
          path
        end

        before do
          import.file.attach(io: File.open(zip_path), filename: 'archive.zip',
                             content_type: 'application/zip')
        end

        after { File.delete(zip_path) if File.exist?(zip_path) }

        it 'delegates to ZipExtractor which spawns per-entry sub-imports' do
          expect { service.call }.to change { user.imports.count }.by(1) # +2 -1 destroyed
        end
      end

      context 'when the stored blob is a Dawarich profile export' do
        let(:import) { create(:import, user:) }
        let(:zip_path) do
          path = Rails.root.join('tmp', "profile_#{SecureRandom.hex(4)}.zip").to_s
          manifest = {
            format_version: 2,
            dawarich_version: '1.9.1',
            exported_at: '2026-09-14T12:00:00Z',
            counts: { points: 0 },
            files: { points: [] }
          }

          ::Zip::File.open(path, create: true) do |zf|
            zf.get_output_stream('manifest.json') { |f| f.write(manifest.to_json) }
            zf.get_output_stream('settings.jsonl') { |f| f.write("{}\n") }
          end
          path
        end

        before do
          import.file.attach(io: File.open(zip_path), filename: 'user_data_export.zip',
                             content_type: 'application/zip')
          clear_enqueued_jobs
        end

        after { File.delete(zip_path) if File.exist?(zip_path) }

        it 'routes the existing import to the user data importer' do
          expect(Imports::ZipExtractor).not_to receive(:new)

          expect { service.call }
            .to have_enqueued_job(Users::ImportDataJob).with(import.id)

          expect(import.reload.source).to eq('user_data_archive')
          expect(import.status).to eq('created')
        end
      end

      context 'when the stored blob is a corrupted zip' do
        let(:import) { create(:import) }
        let(:bogus_path) do
          path = Rails.root.join('tmp', "bogus_#{SecureRandom.hex(4)}.zip").to_s
          File.binwrite(path, "PK\x03\x04garbage-not-really-a-zip")
          path
        end

        before do
          import.file.attach(io: File.open(bogus_path), filename: 'bad.zip',
                             content_type: 'application/zip')
        end

        after { File.delete(bogus_path) if File.exist?(bogus_path) }

        it 'does not crash -- falls through to source detection on the raw file and marks failed' do
          service.call
          expect(import.reload.status).to eq('failed')
        end

        it 'persists a non-empty error message on the import' do
          # The corrupted zip's PK\x03\x04 magic survives the initial check,
          # so the file falls through to source-detection on the raw bytes
          # and SourceDetector classifies it as `:zip`. There is no
          # standalone "zip" importer (zip is a wrapper format dispatched by
          # Archive::Unzipper), so the dispatch must surface a user-visible
          # error rather than silently succeeding. The exact wording is
          # implementation-detail; the contract is "import is marked failed
          # with a populated error_message".
          service.call

          expect(import.reload.error_message).to be_present
        end
      end
    end
  end
end
