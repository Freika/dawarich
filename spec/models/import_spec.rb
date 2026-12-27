# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import, type: :model do
  let(:user) { create(:user) }
  subject(:import) { create(:import, user:) }

  describe 'associations' do
    it { is_expected.to have_many(:points).dependent(:destroy) }
    it 'belongs to a user' do
      expect(user).to be_present
      expect(import.user).to eq(user)
    end
  end

  describe 'validations' do
    it { is_expected.to validate_presence_of(:name) }

    it 'validates uniqueness of name scoped to user_id' do
      create(:import, name: 'test_name', user: user)

      duplicate_import = build(:import, name: 'test_name', user: user)
      expect(duplicate_import).not_to be_valid
      expect(duplicate_import.errors[:name]).to include('has already been taken')

      other_user = create(:user)
      different_user_import = build(:import, name: 'test_name', user: other_user)
      expect(different_user_import).to be_valid
    end

    describe 'file size validation' do
      context 'when user is a trial user' do
        let(:user) do
          user = create(:user)
          user.update!(status: :trial)
          user
        end

        it 'validates file size limit for large files' do
          import = build(:import, user: user)
          mock_file = double(attached?: true, blob: double(byte_size: 12.megabytes))
          allow(import).to receive(:file).and_return(mock_file)

          expect(import).not_to be_valid
          expect(import.errors[:file]).to include('is too large. Trial users can only upload files up to 10MB.')
        end

        it 'allows files under the size limit' do
          import = build(:import, user: user)
          mock_file = double(attached?: true, blob: double(byte_size: 5.megabytes))
          allow(import).to receive(:file).and_return(mock_file)

          expect(import).to be_valid
        end
      end

      context 'when user is a paid user' do
        let(:user) { create(:user, status: :active) }
        let(:import) { build(:import, user: user) }

        it 'does not validate file size limit' do
          allow(import).to receive(:file).and_return(double(attached?: true, blob: double(byte_size: 12.megabytes)))

          expect(import).to be_valid
        end
      end

      context 'when user is an auto-converting trial user (card on file)' do
        let(:user) do
          create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now, subscription_source: :paddle)
        end

        it 'does not validate file size limit' do
          import = build(:import, user: user)
          mock_file = double(attached?: true, blob: double(byte_size: 12.megabytes))
          allow(import).to receive(:file).and_return(mock_file)

          expect(import).to be_valid
        end
      end
    end

    describe 'import count validation' do
      context 'when user is a trial user' do
        let(:user) do
          user = create(:user)
          user.update!(status: :trial)
          user
        end

        it 'allows imports when under the limit' do
          3.times { |i| create(:import, user: user, name: "import_#{i}") }
          new_import = build(:import, user: user, name: 'new_import')

          expect(new_import).to be_valid
        end

        it 'prevents creating more than 5 imports' do
          5.times { |i| create(:import, user: user, name: "import_#{i}") }
          new_import = build(:import, user: user, name: 'import_6')

          expect(new_import).not_to be_valid
          expect(new_import.errors[:base]).to include(
            'Trial users can only create up to 5 imports. Please subscribe to import more files.'
          )
        end
      end

      context 'when user is an active user' do
        let(:user) { create(:user, status: :active) }

        it 'does not validate import count limit' do
          7.times { |i| create(:import, user: user, name: "import_#{i}") }
          new_import = build(:import, user: user, name: 'import_8')

          expect(new_import).to be_valid
        end
      end

      context 'when user is an auto-converting trial user (card on file)' do
        let(:user) do
          create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now, subscription_source: :paddle)
        end

        it 'does not validate import count limit' do
          7.times { |i| create(:import, user: user, name: "import_#{i}") }
          new_import = build(:import, user: user, name: 'import_8')

          expect(new_import).to be_valid
        end
      end
    end
  end

  describe 'enums' do
    it do
      is_expected.to define_enum_for(:source).with_values(
        google_semantic_history: 0,
        owntracks: 1,
        google_records: 2,
        google_phone_takeout: 3,
        gpx: 4,
        immich_api: 5,
        geojson: 6,
        photoprism_api: 7,
        user_data_archive: 8,
        kml: 9,
        csv: 10,
        tcx: 11,
        fit: 12,
        polarsteps: 13,
        google_photos: 14,
        mobile_photo_library: 15,
        swarm: 16
      )
    end
  end

  describe '#years_and_months_tracked' do
    it "buckets months in the user's time zone, not the process zone" do
      tokyo_user = create(:user, settings: { 'timezone' => 'Asia/Tokyo' })
      tokyo_import = create(:import, user: tokyo_user)
      create(:point, user: tokyo_user, import: tokyo_import, timestamp: Time.utc(2024, 10, 31, 20).to_i)

      expect(tokyo_import.years_and_months_tracked).to eq([[2024, 11]])
    end

    let(:import) { create(:import) }
    let(:timestamp) { Time.zone.local(2024, 11, 15) }
    let!(:points) do
      (1..3).map do |i|
        create(:point, import:, timestamp: timestamp + i.minutes)
      end
    end

    it 'returns years and months tracked' do
      expect(import.years_and_months_tracked).to eq([[2024, 11]])
    end
  end

  describe '#migrate_to_new_storage' do
    let(:raw_data) { JSON.parse(Rails.root.join('spec/fixtures/files/geojson/export.json').read) }
    let(:import) { create(:import, source: 'geojson', raw_data:) }

    it 'attaches the stored JSON as an importable file' do
      import.migrate_to_new_storage

      expect(JSON.parse(import.file.download)).to eq(raw_data)
      expect { import.process! }.to change(Point, :count).by(10)
    end

    it 'preserves existing attachments' do
      import.file.attach(io: StringIO.new('original'), filename: 'original.json')
      expect { import.migrate_to_new_storage }.not_to(change { import.reload.file.blob_id })
    end

    it 'skips operational metadata' do
      import.update!(raw_data: { 'skipped_timeless' => 3 })
      import.migrate_to_new_storage
      expect(import.file).not_to be_attached
    end

    it 'supports legacy array-form Google phone takeouts' do
      data = [{ 'timelinePath' => [] }]
      import.update!(source: :google_phone_takeout, raw_data: data)
      import.migrate_to_new_storage
      expect(JSON.parse(import.file.download)).to eq(data)
    end
  end

  describe '#recalculate_stats' do
    let(:import) { create(:import, user:) }
    let!(:point1) { create(:point, import:, user:, timestamp: Time.zone.local(2024, 11, 15).to_i) }
    let!(:point2) { create(:point, import:, user:, timestamp: Time.zone.local(2024, 12, 5).to_i) }

    it 'enqueues stats calculation jobs for each tracked month' do
      expect do
        import.send(:recalculate_stats)
      end.to have_enqueued_job(Stats::CalculatingJob)
        .with(user.id, 2024, 11)
        .and have_enqueued_job(Stats::CalculatingJob).with(user.id, 2024, 12)
    end

    context 'when import has no points' do
      let(:empty_import) { create(:import, user:) }

      it 'does not enqueue any jobs' do
        expect do
          empty_import.send(:recalculate_stats)
        end.not_to have_enqueued_job(Stats::CalculatingJob)
      end
    end
  end

  describe '#claim_additional_data_extraction!' do
    let(:import) do
      create(:import, user: user, source: :google_phone_takeout,
                      additional_data_extraction_status: :completed,
                      additional_data_extraction: { 'counts' => { 'visits' => 1 } })
    end
    let(:payload) { { 'options' => { 'trust_source' => true }, 'started_at' => Time.current.iso8601 } }

    it 'moves the import to pending and stores the payload' do
      expect(import.claim_additional_data_extraction!(payload)).to be true
      expect(import.reload.additional_data_extraction_status).to eq('pending')
      expect(import.additional_data_extraction['options']).to eq('trust_source' => true)
    end

    it 'refuses when another request already moved the status since this instance was loaded' do
      stale = described_class.find(import.id)
      import.claim_additional_data_extraction!(payload)

      expect(stale.claim_additional_data_extraction!(payload)).to be false
      expect(import.reload.additional_data_extraction_status).to eq('pending')
    end
  end
end
