# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Active Record select columns' do
  it 'enumerates model columns instead of selecting every column with a wildcard' do
    sql = Family.where(id: 1).to_sql

    expect(sql).to include('"families"."id"')
    expect(sql).not_to include('"families".*')
  end

  it 'keeps a prepared model read working inside a transaction after a column is added' do
    connection = ActiveRecord::Base.connection
    # The test transaction rolls the column back; prepared statements are what goes stale.
    expect(connection).to be_transaction_open
    expect(connection).to be_prepared_statements

    family = create(:family)
    Family.where(id: family.id).to_a

    connection.execute('ALTER TABLE families ADD COLUMN added_by_a_deploy integer')

    expect(Family.where(id: family.id).to_a).to eq([family])
  end
end
