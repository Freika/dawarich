# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StaleJobsRecoveryJob do
  describe '#perform' do
    let(:user) { create(:user) }

    context 'with stale exports' do
      let!(:stale_export) do
        export = create(:export, user: user, name: 'stale.json', status: :processing,
                        start_at: 1.week.ago, end_at: Time.current)
        export.update_column(:processing_started_at, 3.hours.ago)
        export
      end

      let!(:recent_export) do
        export = create(:export, user: user, name: 'recent.json', status: :processing,
                        start_at: 1.week.ago, end_at: Time.current)
        export.update_column(:processing_started_at, 30.minutes.ago)
        export
      end

      it 'marks stale exports as failed' do
        described_class.new.perform

        expect(stale_export.reload.status).to eq('failed')
      end

      it 'sets error_message on stale exports' do
        described_class.new.perform

        expect(stale_export.reload.error_message).to include('stuck in processing')
      end

      it 'does not affect recent exports' do
        described_class.new.perform

        expect(recent_export.reload.status).to eq('processing')
      end

      it 'creates a notification for stale exports' do
        expect { described_class.new.perform }.to change { Notification.count }.by(1)
        expect(Notification.last.action_path).to eq('/exports')
      end

      it 'persists the error and notification in the recipient saved locale' do
        user.update!(settings: { 'locale' => 'fr' })

        I18n.with_locale(:en) { described_class.new.perform }

        expect(stale_export.reload.error_message)
          .to eq("Le délai d'exportation a expiré car son traitement était bloqué")
        notification = Notification.find_by!(user:)
        expect(notification.title).to eq("L'exportation a échoué")
        expect(notification.content).to include("L'exportation \"stale.json\" était bloquée")
      end
    end

    context 'with stale imports' do
      let!(:stale_import) do
        imp = create(:import, user: user, status: :processing)
        imp.update_column(:processing_started_at, 7.hours.ago)
        imp
      end

      let!(:recent_import) do
        imp = create(:import, user: user, status: :processing)
        imp.update_column(:processing_started_at, 2.hours.ago)
        imp
      end

      it 'marks stale imports as failed' do
        described_class.new.perform

        expect(stale_import.reload.status).to eq('failed')
      end

      it 'sets error_message on stale imports' do
        described_class.new.perform

        expect(stale_import.reload.error_message).to include('stuck in processing')
      end

      it 'does not affect recent imports' do
        described_class.new.perform

        expect(recent_import.reload.status).to eq('processing')
      end

      it 'creates a notification for stale imports' do
        expect { described_class.new.perform }.to change { Notification.count }.by(1)
        expect(Notification.last.action_path).to eq('/imports')
      end

      it 'persists the error and notification in the recipient saved locale' do
        user.update!(settings: { 'locale' => 'fr' })

        I18n.with_locale(:en) { described_class.new.perform }

        expect(stale_import.reload.error_message)
          .to eq("Le délai d'importation a expiré car son traitement était bloqué")
        notification = Notification.find_by!(user:)
        expect(notification.title).to eq("L'importation a échoué")
        expect(notification.content).to include("L'importation de \"#{stale_import.name}\"")
      end
    end

    context 'with an abandoned account restore' do
      include ActionCable::TestHelper
      include Turbo::Streams::StreamName

      let(:archive) { create(:import, user:, source: :user_data_archive, status: :processing) }

      before { archive.update_column(:processing_started_at, 7.hours.ago) }

      it 'marks it failed and notifies the owner only once' do
        messages = capture_broadcasts(stream_name_from([user, :imports])) { 2.times { described_class.perform_now } }

        expect(messages.sole).to include(%(target="import_#{archive.id}"), 'data-import-status="failed"')

        expect(archive.reload).to be_failed
        expect(user.notifications.where(kind: :error).sole.content).to include(archive.name)
      end

      it 'recovers an abandoned restore when advisory locks are disabled' do
        allow(Users::DataLock).to receive(:enabled?).and_return(false)

        2.times { described_class.perform_now }

        expect(archive.reload).to be_failed
        expect(user.notifications.where(kind: :error).sole.content).to include(archive.name)
      end

      %i[completed processing].each do |status|
        it "leaves a newer #{status} state untouched after the scan" do
          allow(Users::DataLock).to receive(:with_exclusive).and_wrap_original do |method, id, &block|
            archive.update_columns(status:, processing_started_at: Time.current)
            method.call(id, &block)
          end

          expect { described_class.perform_now }.not_to change(Notification, :count)
          expect(archive.reload.status).to eq(status.to_s)
        end
      end
    end

    context 'with no stale jobs' do
      it 'does not create any notifications' do
        expect { described_class.new.perform }.not_to(change { Notification.count })
      end
    end
  end
end
