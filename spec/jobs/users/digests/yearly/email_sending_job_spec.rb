# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::Yearly::EmailSendingJob, type: :job do
  include ActiveSupport::Testing::TimeHelpers
  before { allow(DawarichSettings).to receive(:email_configured?).and_return(true) }

  let(:user) { create(:user, settings: { 'yearly_digest_emails_enabled' => true }) }
  let(:year) { 2024 }
  let!(:digest) { create(:users_digest, user: user, year: year, period_type: :yearly) }

  it 'enqueues to the mailers queue' do
    expect(described_class.new.queue_name).to eq('mailers')
  end

  it 'sends the email and marks sent_at when all conditions are met' do
    expect do
      described_class.new.perform(user.id, year)
    end.to have_enqueued_mail(Users::DigestsMailer, :year_end_digest)
    expect(digest.reload.sent_at).to be_present
  end

  it 'skips when the toggle is off' do
    user.update!(settings: user.settings.merge('yearly_digest_emails_enabled' => false))

    expect do
      described_class.new.perform(user.id, year)
    end.not_to have_enqueued_mail(Users::DigestsMailer, :year_end_digest)
  end

  it 'skips when sent_at is already present (idempotent)' do
    digest.update!(sent_at: 1.day.ago)

    expect do
      described_class.new.perform(user.id, year)
    end.not_to have_enqueued_mail(Users::DigestsMailer, :year_end_digest)
  end

  it 'skips when the digest record is missing' do
    digest.destroy!

    expect do
      described_class.new.perform(user.id, year)
    end.not_to have_enqueued_mail(Users::DigestsMailer, :year_end_digest)
  end

  it 'skips when distance is zero' do
    digest.update!(distance: 0)

    expect do
      described_class.new.perform(user.id, year)
    end.not_to have_enqueued_mail(Users::DigestsMailer, :year_end_digest)
  end

  it 'does not send or mark the email for the in-progress year' do
    travel_to(Time.utc(2026, 12, 10, 9)) do
      digest = create(:users_digest, user: user, year: 2026, distance: 10_000)
      expect do
        described_class.perform_now(user.id, 2026)
      end.not_to have_enqueued_mail(Users::DigestsMailer, :year_end_digest)
      expect(digest.reload.sent_at).to be_nil
    end
  end

  it 'delivers the January email for the finished year exactly once' do
    travel_to(Time.utc(2027, 1, 2, 7)) do
      digest = create(:users_digest, user: user, year: 2026, distance: 10_000)

      expect do
        described_class.perform_now(user.id, 2026)
        described_class.perform_now(user.id, 2026)
      end.to have_enqueued_mail(Users::DigestsMailer, :year_end_digest).exactly(:once)
      expect(digest.reload.sent_at).to eq Time.utc(2027, 1, 2, 7)
    end
  end

  it 'does not raise when the user does not exist' do
    expect { described_class.new.perform(999_999, year) }.not_to raise_error
  end

  it 'does not send when the user is soft-deleted' do
    user.mark_as_deleted!

    expect do
      described_class.new.perform(user.id, year)
    end.not_to have_enqueued_mail(Users::DigestsMailer, :year_end_digest)
  end
end
