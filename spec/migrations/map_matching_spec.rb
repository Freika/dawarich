# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20260921120000_add_map_matching_to_tracks.rb')
require Rails.root.join('db/migrate/20260921120100_add_matched_path_index_to_tracks.rb')

RSpec.describe 'Map matching migrations', :non_transactional do
  let(:connection) { ActiveRecord::Base.connection }
  let(:columns) { AddMapMatchingToTracks.new }
  let(:index) { AddMatchedPathIndexToTracks.new }
  let(:user) { create(:user) }
  let(:track) { create(:track, user:) }

  after do
    columns.up
    index.up
    user.points.delete_all
    user.tracks.delete_all
    user.destroy!
  end

  it 'resumes partial columns and an interrupted index' do
    index.down
    connection.remove_column :tracks, :matched_path
    columns.up
    expect(connection.column_exists?(:tracks, :matched_path)).to be(true)

    # A failed concurrent build leaves an invalid index with the requested name.
    create_list(:track, 2, user:)
    expect do
      connection.execute('CREATE UNIQUE INDEX CONCURRENTLY index_tracks_on_matched_path ON tracks ((1))')
    end.to raise_error(ActiveRecord::RecordNotUnique)

    index.up
    index.up
    expect(connection.select_value(<<~SQL)).to be(true)
      SELECT indisvalid FROM pg_index WHERE indexrelid = 'index_tracks_on_matched_path'::regclass
    SQL
    rebuilt = connection.indexes(:tracks).find { |item| item.name == 'index_tracks_on_matched_path' }
    expect(rebuilt.using.to_s).to eq('gist')
    expect(rebuilt.where).to include('matched_path IS NOT NULL')
  end

  it 'retains recorded tracks and points on replay' do
    point = create(:point, user:, track:)
    recorded = [track.original_path.as_text, point.lonlat.as_text, point.timestamp]
    2.times { index.down }
    2.times { columns.down }
    2.times { columns.up }
    2.times { index.up }

    expect([track.reload.original_path.as_text, point.reload.lonlat.as_text, point.timestamp]).to eq(recorded)
    expect(point.track_id).to eq(track.id)
    expect(track.map_matching_data).to eq({})
    expect(track.matched_path).to be_nil
    expect(connection.index_exists?(:tracks, :matched_path)).to be(true)
  end
end
