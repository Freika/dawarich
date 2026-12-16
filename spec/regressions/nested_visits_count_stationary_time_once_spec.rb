# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Nested visits count elapsed stationary time once' do
  let(:user) { create(:user, settings: { 'timezone' => 'UTC' }) }
  let(:import) do
    create(:import, user: user, source: :google_phone_takeout,
                    name: 'synthetic-timeline.json', skip_background_processing: true)
  end

  it 'keeps both imported visits but counts their shared minutes only once in the day summary' do
    # Made-up coordinates in the open South Pacific, far from real places.
    segments = [
      ['00:00:00', '00:10:00', 0, 'synthetic-parent', '-48.12345°,-133.54321°'],
      ['00:02:00', '00:06:00', 1, 'synthetic-child', '-48.12345°,-133.53721°']
    ].map do |started, ended, level, place_id, coordinates|
      {
        startTime: "2024-01-15T#{started}Z",
        endTime: "2024-01-15T#{ended}Z",
        visit: {
          hierarchyLevel: level,
          topCandidate: {
            placeId: place_id,
            semanticType: 'TYPE_UNKNOWN',
            placeLocation: { latLng: coordinates },
            probability: 0.9
          }
        }
      }
    end
    import.file.attach(io: StringIO.new({ semanticSegments: segments }.to_json),
                       filename: 'Timeline.json', content_type: 'application/json')

    EnhancedImport::ExtractJob.new.perform(import.id)

    expect(import.reload.additional_data_extraction_status).to eq('completed')
    expect(user.visits.order(:started_at).pluck(:duration)).to eq([10, 4])

    days = Timeline::DayAssembler.new(
      user,
      privacy_zone_masker: Maps::PrivacyZoneMasker.none,
      start_at: '2024-01-15T00:00:00Z',
      end_at: '2024-01-15T23:59:59Z'
    ).call

    expect(days.size).to eq(1)
    expect(days.first[:entries].pluck(:visit_id)).to match_array(user.visits.pluck(:id))
    expect(days.first[:summary][:time_stationary_minutes]).to eq(10)
  end
end
