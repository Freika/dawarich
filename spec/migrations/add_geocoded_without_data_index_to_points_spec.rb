# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261231120000_add_geocoded_without_data_index_to_points')

RSpec.describe AddGeocodedWithoutDataIndexToPoints, :non_transactional do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }
  let(:index_name) { 'index_points_on_user_id_geocoded_without_data' }
  let(:user) { create(:user) }

  before do
    migration.migrate(:down)
    create(:point, user:, timestamp: 1_700_000_000, reverse_geocoded_at: Time.current, city: nil)
    create(:point, user:, timestamp: 1_700_000_060, reverse_geocoded_at: Time.current, city: 'Synthetic City')
  end

  after do
    migration.migrate(:up)
    user.points.delete_all
    user.destroy!
  end

  it 'repairs an interrupted concurrent build' do
    # A failed unique build leaves a real invalid index without modifying the system catalog.
    expect do
      connection.execute("CREATE UNIQUE INDEX CONCURRENTLY #{index_name} ON points (user_id)")
    end.to raise_error(ActiveRecord::RecordNotUnique)
    expect(connection.index_exists?(:points, :user_id, name: index_name, valid: false)).to be(true)

    migration.migrate(:up)
    index = connection.indexes(:points).find { |entry| entry.name == index_name }
    expect(index).to be_valid
    expect(index.unique).to be(false)
    expect(index.columns).to eq(%w[user_id])
    expect(index.where).to include('reverse_geocoded_at IS NOT NULL', 'city IS NULL', 'country_id IS NULL')
  end

  it 'keeps point data and reuses a valid index across retries' do
    rows = user.points.order(:id).map(&:attributes)
    migration.migrate(:up)
    oid = -> { connection.select_value("SELECT '#{index_name}'::regclass::oid") }
    expect { migration.migrate(:up) }.not_to change(&oid)

    2.times { migration.migrate(:down) }
    expect(connection.index_name_exists?(:points, index_name)).to be(false)
    expect(user.points.order(:id).map(&:attributes)).to eq(rows)
  end
end
