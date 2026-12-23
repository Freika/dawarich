# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::Yearly::WrappedNudgeUserJob, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  around { |example| travel_to(Time.utc(2026, 12, 10, 9)) { example.run } }

  let(:user) { create(:user) }
  let(:year) { 2026 }

  before do
    allow(DawarichSettings).to receive(:email_configured?).and_return(true)
    allow(SvgRasterizer).to receive(:call).and_return('PNG')
    defaults = Users::DigestsMailer.default_params.merge(from: 'hi@dawarich.app')
    allow(Users::DigestsMailer).to receive(:default_params).and_return(defaults)
    ActionMailer::Base.deliveries.clear
  end

  def create_points(user, country: 'Germany', city: 'Berlin')
    base = Time.utc(2026, 12, 2, 10).to_i
    8.times do |index|
      create(:point, user:, lonlat: "POINT(#{13.4 + (index * 0.01)} #{52.5 + (index * 0.01)})",
                     timestamp: base + (index * 600), country_name: country, city:)
    end
  end

  def digest
    user.digests.yearly.find_by(year:)
  end

  def nudge_mails
    ActionMailer::Base.deliveries.select { |mail| mail.subject.to_s.include?('Wrapped') }
  end

  it 'queues on digests' do
    expect(described_class.new.queue_name).to eq('digests')
  end

  context 'when the user has a Wrapped-eligible year' do
    before { create_points(user) }

    it 'notifies and mails once across two runs' do
      expect do
        perform_enqueued_jobs { described_class.perform_now(user.id) }
        perform_enqueued_jobs { described_class.perform_now(user.id) }
      end.to change { user.notifications.count }.by(1)

      expect(nudge_mails.size).to eq(1)
    end

    it 'marks the digest and links the notification to the Wrapped page' do
      described_class.perform_now(user.id)

      expect(digest.sharing_settings['wrapped_nudge_sent_at']).to be_present
      expect(user.notifications.last.action_path).to eq("/users/digests/#{year}/wrapped")
    end

    it 'attaches the passport spread inline' do
      perform_enqueued_jobs { described_class.perform_now(user.id) }

      expect(SvgRasterizer).to have_received(:call).with(anything, width: 1140, height: 850)
      expect(nudge_mails.first.attachments.first.filename).to eq('wrapped.png')
    end

    it 'never enqueues the year-end digest nor touches sent_at' do
      expect { described_class.perform_now(user.id) }
        .not_to have_enqueued_mail(Users::DigestsMailer, :year_end_digest)
      expect(digest.sent_at).to be_nil
      expect(enqueued_jobs.map { |job| job['job_class'] }).not_to include('Users::Digests::Yearly::EmailSendingJob')
    end

    it 'enqueues the wrapped_ready mail' do
      expect { described_class.perform_now(user.id) }
        .to have_enqueued_mail(Users::DigestsMailer, :wrapped_ready)
    end

    it 'notifies without mailing when the instance has no SMTP server' do
      allow(DawarichSettings).to receive(:email_configured?).and_return(false)

      expect { described_class.perform_now(user.id) }
        .not_to have_enqueued_mail(Users::DigestsMailer, :wrapped_ready)
      expect(user.notifications.count).to eq(1)
    end

    it 'sends the mail without an image when the render raises' do
      allow(SvgRasterizer).to receive(:call).and_raise(Timeout::Error)

      expect { perform_enqueued_jobs { described_class.perform_now(user.id) } }
        .to change { user.notifications.count }.by(1)

      mail = nudge_mails.first
      expect(mail).to be_present
      expect(mail.attachments).to be_empty
      expect(mail.html_part.body.to_s).not_to include('<img')
      expect(mail.html_part.body.to_s).to include("/users/digests/#{year}/wrapped")
      expect(digest.sharing_settings['wrapped_nudge_sent_at']).to be_present
    end

    it 'skips a user with yearly digest emails off' do
      user.update!(settings: user.settings.merge('yearly_digest_emails_enabled' => false))

      expect { described_class.perform_now(user.id) }
        .not_to have_enqueued_mail(Users::DigestsMailer, :wrapped_ready)
      expect(user.notifications.count).to eq(0)
    end

    it 'does nothing for a missing user' do
      expect { described_class.perform_now(0) }.not_to raise_error
    end

    it 'recalculates only the current month before the year' do
      january = create(:stat, user:, year:, month: 1, distance: 777)
      january.update_columns(updated_at: 1.week.ago)

      described_class.perform_now(user.id)

      expect(january.reload.updated_at).to be_within(1.second).of(1.week.ago)
      expect(user.stats.find_by(year:, month: 12).distance).to be_positive
    end

    context 'when the digest changes while the job runs' do
      def change_digest_during_calculation(&change)
        allow_any_instance_of(Users::Digests::CalculateYear).to receive(:call).and_wrap_original do |original, *args|
          calculated = original.call(*args)
          change.call(Users::Digest.find(calculated.id))
          calculated
        end
      end

      it 'keeps a privacy toggle changed in the meantime' do
        change_digest_during_calculation { |fresh| fresh.update_wrapped_visibility!('map' => false) }

        described_class.perform_now(user.id)

        expect(digest.wrapped_visible?('map')).to be(false)
        expect(digest.wrapped_nudged?).to be(true)
      end

      it 'sends nothing when another run claimed the nudge first' do
        change_digest_during_calculation(&:mark_wrapped_nudged!)

        expect { described_class.perform_now(user.id) }
          .not_to have_enqueued_mail(Users::DigestsMailer, :wrapped_ready)
        expect(user.notifications.count).to eq(0)
      end
    end

    it 'uses the user locale for the notification title' do
      user.update!(settings: user.settings.merge('locale' => 'de'))

      described_class.perform_now(user.id)

      expect(user.notifications.last.title).to eq(I18n.t('wrapped.nudge.title', year:, locale: :de))
    end
  end

  context 'when the digest is not eligible' do
    before { create_points(user, country: nil, city: nil) }

    it 'neither notifies nor mails nor marks' do
      expect { described_class.perform_now(user.id) }
        .not_to have_enqueued_mail(Users::DigestsMailer, :wrapped_ready)
      expect(user.notifications.count).to eq(0)
      expect(digest&.sharing_settings.to_h['wrapped_nudge_sent_at']).to be_nil
    end
  end

  context 'when the user has no stats at all' do
    it 'does nothing' do
      expect { described_class.perform_now(user.id) }
        .not_to have_enqueued_mail(Users::DigestsMailer, :wrapped_ready)
    end
  end
end
