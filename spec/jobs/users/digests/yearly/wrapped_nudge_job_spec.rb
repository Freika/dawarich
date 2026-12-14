# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::Yearly::WrappedNudgeJob, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  around { |example| travel_to(Time.utc(2026, 12, 10, 9)) { example.run } }

  let(:year) { Time.current.year }
  let!(:active_user) { create(:user, status: :active) }
  let!(:trial_user) { create(:user, status: :trial) }
  let!(:opted_out_user) { create(:user, status: :active) }
  let!(:inactive_user) { create(:user) }
  let!(:no_stats_user) { create(:user, status: :active) }
  let!(:last_year_user) { create(:user, status: :active) }

  before do
    opted_out_user.update!(settings: opted_out_user.settings.merge('yearly_digest_emails_enabled' => false))
    inactive_user.update_column(:status, 0)

    [active_user, trial_user, opted_out_user, inactive_user].each { |user| create(:stat, user:, year:, month: 1) }
    create(:stat, user: last_year_user, year: year - 1, month: 1)
  end

  it 'queues on digests' do
    expect(described_class.new.queue_name).to eq('digests')
  end

  it 'enqueues one user job per eligible user and nothing else' do
    described_class.perform_now

    enqueued = enqueued_jobs.select { |job| job['job_class'] == 'Users::Digests::Yearly::WrappedNudgeUserJob' }

    expect(enqueued.flat_map { |job| job['arguments'] }).to contain_exactly(active_user.id, trial_user.id)
    expect(enqueued.size).to eq(enqueued_jobs.size)
  end

  it 'staggers each batch two minutes after the previous one' do
    stub_const("#{described_class}::BATCH_SIZE", 1)

    described_class.perform_now

    expect(Users::Digests::Yearly::WrappedNudgeUserJob).to have_been_enqueued.with(active_user.id).at(Time.current)
    expect(Users::Digests::Yearly::WrappedNudgeUserJob)
      .to have_been_enqueued.with(trial_user.id).at(2.minutes.from_now)
  end

  it 'enqueues the user jobs on the digests queue' do
    described_class.perform_now

    expect(enqueued_jobs.map { |job| job['queue_name'] }.uniq).to eq(['digests'])
  end
end
