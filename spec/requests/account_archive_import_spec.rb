# frozen_string_literal: true

require 'rails_helper'
require 'zip'

RSpec.describe 'Account archive import', type: :request do
  include ActionCable::TestHelper
  include Turbo::Streams::StreamName

  let(:user) { create(:user) }
  let(:reference) { { name: 'walk.gpx', source: 'gpx', created_at: '2025-01-01T00:00:00Z' } }
  let(:original) { reference.merge(status: 'completed', processed: 1, points_count: 1, raw_points: 1) }
  let(:points) do
    [
      { timestamp: 1_735_689_600, lonlat: 'POINT(2 1)', import_reference: reference },
      { timestamp: 1_735_689_601, lonlat: 'POINT(4 3)' },
      { timestamp: 1_735_689_602, lonlat: 'POINT(6 5)' }
    ]
  end
  let(:v1) { { 'data.json' => { imports: [original], points: points }.to_json } }
  let(:v2) do
    {
      'manifest.json' => { format_version: 2, files: { points: ['points/2025-01.jsonl'] } }.to_json,
      'imports.jsonl' => original.to_json,
      'points/2025-01.jsonl' => points.map(&:to_json).join("\n")
    }
  end

  before { sign_in user }

  def upload(entries)
    io = Zip::OutputStream.write_buffer do |zip|
      entries.each do |name, data|
        zip.put_next_entry(name)
        zip.write(data)
      end
    end
    io.rewind
    blob = ActiveStorage::Blob.create_and_upload!(io:, filename: 'backup.zip', content_type: 'application/zip')
    expect { post import_settings_users_path, params: { archive: blob.signed_id } }
      .to have_enqueued_job(Import::ProcessJob)
    archive = user.imports.find_by!(name: 'backup.zip')
    expect { perform_enqueued_jobs(only: Import::ProcessJob) }
      .to have_enqueued_job(Users::ImportDataJob).with(archive.id).once
    expect(archive.reload).to have_attributes(status: 'created', processing_started_at: nil)
    archive
  end

  def run_archive_job(archive)
    messages = capture_broadcasts(stream_name_from([user, :imports])) do
      perform_enqueued_jobs(only: Users::ImportDataJob)
    end
    Nokogiri::HTML.fragment(messages.join).css("turbo-stream[action=replace][target=import_#{archive.id}] tr")
  end

  %i[v1 v2].each do |version|
    it "restores #{version} once and updates the original row on the live stream and on reload" do
      stub_const('Users::ImportData::V2Handler::BATCH_SIZE', 1) if version == :v2
      create(:point, user:, timestamp: points.last[:timestamp], lonlat: points.last[:lonlat])
      create(:point, user:, timestamp: 1_735_689_700)
      archive = upload(public_send(version))
      rows = run_archive_job(archive)

      expect(archive.reload).to have_attributes(status: 'completed', processed: 2, points_count: 2,
                                                raw_points: 3, doubles: 1, error_message: nil)
      expect(archive.processing_started_at).to be_present
      expect(user.reload.points_count).to eq(4)
      expect(user.points.count).to eq(4)
      expect(user.imports.find_by!(name: 'walk.gpx').points.count).to eq(1)
      expect(rows.pluck('data-import-status')).to eq(%w[processing completed])
      expect(rows.last['data-points-total']).to eq('2')
      expect(rows.last.at_css('[data-status-display]').text).to include(I18n.t('statuses.completed'))
      get imports_path
      row = Nokogiri::HTML(response.body).at_css("#import_#{archive.id}")
      expect(row['data-import-status']).to eq('completed')
      expect(row['data-points-total']).to eq('2')
      expect(row.css('a').pluck('href').grep(/import_id=/)).to be_empty
      expect(rows.last.css('a').pluck('href').grep(/import_id=/)).to be_empty
      original_id = user.imports.find_by!(name: 'walk.gpx').id
      expect(response.body).to include(points_path(import_id: original_id))

      expect { Import::ProcessJob.perform_now(archive.id) }.not_to have_enqueued_job(Users::ImportDataJob)
      expect { Users::ImportDataJob.perform_now(archive.id) }.not_to(change { user.notifications.count })
      Import::UpdatePointsCountJob.perform_now(archive.id)
      expect(archive.reload.processed).to eq(2)
      expect(user.points.count).to eq(4)
      expect(Import::ProcessJob).not_to have_been_enqueued
    end
  end

  it 'shows an unsupported archive as failed without reporting success or retrying' do
    archive = upload('readme.txt' => 'no export')
    allow(Rails.logger).to receive(:info).and_call_original
    expect(ExceptionReporter).not_to receive(:call)

    rows = run_archive_job(archive)

    expect(archive.reload).to be_failed
    expect(archive.error_message).to eq(I18n.t('services.users.import_data.unknown_export_format'))
    expect(rows.pluck('data-import-status')).to eq(%w[processing failed])
    expect(rows.last.at_css('[data-status-display]').text).to include(I18n.t('statuses.failed'))
    expect { Import::ProcessJob.perform_now(archive.id) }.not_to have_enqueued_job(Users::ImportDataJob)
    expect { Users::ImportDataJob.perform_now(archive.id) }.not_to(change { archive.reload.updated_at })
    expect(user.notifications.where(kind: :error).count).to eq(1)
    expect(Rails.logger).not_to have_received(:info).with(/Import completed successfully/)
    expect(user.points.count).to eq(0)
  end

  it 'keeps the unsupported manifest version in the failure message' do
    archive = upload('manifest.json' => { format_version: 99 }.to_json)

    run_archive_job(archive)

    expect(archive.reload).to be_failed
    expect(archive.error_message).to include('99')
  end

  it 'does not report success when the restore transaction rolls back without propagating an error' do
    archive = upload(v2)
    allow(ExceptionReporter).to receive(:call)
    allow(Point).to receive(:upsert_all).and_raise(ActiveRecord::Rollback)

    expect { Users::ImportDataJob.perform_now(archive.id) }.to raise_error('Archive restore rolled back')
    expect(archive.reload).to be_failed
    expect(user.imports.count).to eq(1)
  end

  it 'fails a point batch exception instead of counting the batch as duplicates' do
    archive = upload(v1)
    allow(ExceptionReporter).to receive(:call)
    allow(Point).to receive(:upsert_all).and_raise('point write failed')

    expect { Users::ImportDataJob.perform_now(archive.id) }.to raise_error('point write failed')

    expect(archive.reload).to have_attributes(status: 'failed', error_message: 'point write failed', doubles: 0)
    expect(user.imports.count).to eq(1)
    expect(user.notifications.where(kind: :info)).not_to exist
  end

  it 'rolls back a late exception and allows a clean retry of the same archive' do
    archive = upload(v2)
    allow(ExceptionReporter).to receive(:call)
    allow_any_instance_of(Users::ImportData).to receive(:create_success_notification).and_raise('late failure')

    expect { Users::ImportDataJob.perform_now(archive.id) }.to raise_error('late failure')
    expect(archive.reload).to have_attributes(status: 'failed', error_message: 'late failure')
    expect(user.points.count).to eq(0)
    expect(user.notifications.where(kind: :error).count).to eq(1)

    allow_any_instance_of(Users::ImportData).to receive(:create_success_notification).and_call_original
    expect { Users::ImportDataJob.perform_now(archive.id, retry_failed: true) }.to change { user.points.count }.by(3)
    expect(archive.reload).to have_attributes(status: 'completed', error_message: nil, processed: 3)
  end
end
