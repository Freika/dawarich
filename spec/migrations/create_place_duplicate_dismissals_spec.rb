# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261220202000_create_place_duplicate_dismissals')

RSpec.describe CreatePlaceDuplicateDismissals do
  let(:migration) { described_class.new }
  let(:connection) { ActiveRecord::Base.connection }
  let(:table) { :place_duplicate_dismissals }

  it 'repairs a partial install missing the unique index and foreign key' do
    connection.remove_index(table, %i[user_id group_key])
    connection.remove_foreign_key(table, :users)
    migration.migrate(:up)
    expect(connection.index_exists?(table, %i[user_id group_key], unique: true)).to be(true)
    expect(connection.foreign_key_exists?(table, :users, on_delete: :cascade)).to be(true)
  end

  it 'preserves dismissals and places on replay and removes only dismissals on rollback' do
    owner = create(:user)
    places = create_list(:place, 2, user: owner)
    group = Places::PossibleDuplicates.new(user: owner).call.sole
    dismissal = owner.place_duplicate_dismissals.create!(group_key: group.key)

    migration.migrate(:up)
    expect(dismissal.reload.group_key).to eq(group.key)
    migration.migrate(:down)
    expect(connection.table_exists?(table)).to be(false)
    expect(owner.places.reload).to match_array(places)
    migration.migrate(:up)
    expect(owner.place_duplicate_dismissals.reload).to be_empty
  end
end
