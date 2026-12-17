# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EnhancedImport::Adapters::GooglePhoneTakeoutAdapter do
  let(:import) { create(:import, source: :google_phone_takeout) }
  let(:path) { Rails.root.join('spec/fixtures/files/google/timeline_new_format.json').to_s }

  it 'streams visits and tracks without buffering the whole file' do
    expect(Oj).not_to receive(:saj_parse)

    extracted = described_class.new(import, path).translate.to_a

    expect(extracted.map { |item| item.class.name.demodulize }.uniq).to include('Visit')
  end

  it 'reads legacy place IDs and skips malformed array visits' do
    entries = ['geo:12.5,-34.5', 'geo:bad,1', 'geo:92,0', 'geo:12,181', nil].map do |location|
      { startTime: '2024-01-15T00:00:00Z', endTime: '2024-01-15T01:00:00Z',
        visit: { topCandidate: { placeID: 'example', placeLocation: location } } }
    end

    entries.unshift(entries.first.merge(endTime: 123))

    Tempfile.create do |file|
      file.write(entries.to_json)
      file.flush
      visit = described_class.new(import, file.path).translate.to_a.sole
      expect(visit.place).to have_attributes(external_place_id: 'google:example', latitude: 12.5, longitude: -34.5)
    end
  end
end
