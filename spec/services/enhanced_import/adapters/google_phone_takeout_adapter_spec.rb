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

  it 'extracts a tram ride as a train track instead of dropping it' do
    Tempfile.create(['timeline', '.json']) do |file|
      file.write({ semanticSegments: [{
        startTime: '2024-01-15T00:10:00Z', endTime: '2024-01-15T00:13:00Z',
        activity: {
          start: { latLng: '20.0°, 20.030°' }, end: { latLng: '20.0°, 20.039°' }, distanceMeters: 1000,
          topCandidate: { type: 'IN_TRAM', probability: 0.9 }
        }
      }] }.to_json)
      file.flush

      tracks = described_class.new(import, file.path).translate.to_a

      expect(tracks.map(&:transportation_mode)).to eq(['train'])
    end
  end
end
