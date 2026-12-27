# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'imports:migrate_to_new_storage' do
  it 'ignores path strings already in the database and migrates inline records only once' do
    path = Rails.root.join('spec/fixtures/files/geojson/export.json').to_s
    skipped = create(:import, source: :geojson, raw_data: path)
    data = { 'locations' => [{ 'latitudeE7' => 0, 'longitudeE7' => 0 }] }
    inline = create(:import, source: :google_records, raw_data: data)
    task = Rake::Task['imports:migrate_to_new_storage']

    expect { task.execute }.to change(ActiveStorage::Blob, :count).by(1)
    expect(skipped.reload.file).not_to be_attached
    expect(skipped.raw_data).to eq(path)
    expect(JSON.parse(inline.reload.file.download)).to eq(data)
    expect { task.execute }.not_to change(ActiveStorage::Blob, :count)
  end
end
