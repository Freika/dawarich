# frozen_string_literal: true

require 'rails_helper'
require 'rake'

RSpec.describe 'e2e:seed_wrapped_digest' do
  let!(:user) { create(:user, email: 'demo@dawarich.app') }
  let(:year) { Time.current.year }

  before(:all) do
    Rails.application.load_tasks if Rake::Task.tasks.none? { |t| t.name == 'e2e:seed_wrapped_digest' }
  end

  after { Rake::Task['e2e:seed_wrapped_digest'].reenable }

  def run_task
    Rake::Task['e2e:seed_wrapped_digest'].reenable
    Rake::Task['e2e:seed_wrapped_digest'].invoke
  end

  it 'plants a yearly digest for the demo user in the current year' do
    run_task

    digest = user.digests.yearly.find_by!(year:)
    expect(digest.travel_patterns['visited_country_codes']).to eq(%w[DE FR IT])
  end

  it 'plants the four sandbox cities across three countries' do
    run_task

    toponyms = user.digests.yearly.find_by!(year:).toponyms
    expect(toponyms.map { |country| country['country'] }).to eq(%w[Germany France Italy])
    expect(toponyms.flat_map { |country| country['cities'].pluck('city') }).to eq(%w[Berlin Leipzig Paris Rome])
  end

  it 'replaces the digest instead of duplicating it when run again' do
    run_task
    user.digests.yearly.find_by!(year:).update!(distance: 1)
    run_task

    expect(user.digests.yearly.where(year:).count).to eq(1)
    expect(user.digests.yearly.find_by!(year:).distance).to be > 1
  end

  it 'turns sharing off again when replacing the digest' do
    run_task
    user.digests.yearly.find_by!(year:).enable_sharing!(expiration: 'never')
    run_task

    expect(user.digests.yearly.find_by!(year:)).not_to be_sharing_enabled
  end
end
