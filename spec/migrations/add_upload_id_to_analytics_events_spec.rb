# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261208100000_add_upload_id_to_analytics_events.rb')

RSpec.describe AddUploadIdToAnalyticsEvents, :non_transactional do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }

  after do
    migration.migrate(:up)
    AnalyticsEvent.reset_column_information
  end

  it 'rolls back and replays without losing recorded events' do
    event = AnalyticsEvent.record(user: create(:user), event: :import_succeeded, dedup_key: 'import_succeeded:1')

    migration.migrate(:down)
    expect(connection.column_exists?(:analytics_events, :upload_id)).to be(false)

    2.times { migration.migrate(:up) }
    AnalyticsEvent.reset_column_information

    expect(connection.index_exists?(:analytics_events, %i[user_id upload_id])).to be(true)
    expect(AnalyticsEvent.find(event.id).dedup_key).to eq('import_succeeded:1')
  end
end
