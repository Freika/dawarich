# frozen_string_literal: true

require 'rails_helper'

RSpec.describe GoogleMaps::SemanticHistoryImporter do
  describe '#call' do
    subject(:parser) { described_class.new(import, user.id).call }

    let(:user) { create(:user) }
    let!(:import) { create(:import, user:) }
    let(:file_path) { Rails.root.join("spec/fixtures/files/google/location-history/#{file_name}.json") }

    before do
      import.file.attach(
        io: File.open(file_path),
        filename: 'semantic_history.json',
        content_type: 'application/json'
      )
    end

    context 'with mixed coordinates' do
      let(:file_name) { 'with_activitySegment_with_startLocation' }

      it 'checks the raw points before the geographic adapter can wrap their longitude' do
        importer = described_class.new(import, user.id)
        allow(importer).to receive(:points_data).and_return(
          [{ lonlat: 'POINT(181 12)', timestamp: 1_700_000_000, motion_data: {} },
           { lonlat: 'POINT(15 12)', timestamp: 1_700_000_001, motion_data: {} }]
        )
        importer.call
        expect(user.points.sole.lon).to eq(15)
      end
    end

    context 'when a batch fails to save' do
      let(:file_name) { 'with_activitySegment_with_startLocation' }

      before { allow(Point).to receive(:upsert_all).and_raise(StandardError, 'Database error') }

      it 'reports it once and leads to the import list' do
        parser
        described_class.new(import, user.id).call

        notifications = user.notifications.where(kind: :error)
        expect(notifications.count).to eq(1)
        expect(notifications.first.content).to include('Database error')
        expect(notifications.first.action_path).to eq('/imports')
      end
    end

    context 'when activitySegment is present' do
      context 'when startLocation is blank' do
        let(:file_name) { 'with_activitySegment_without_startLocation' }

        it 'creates a point' do
          expect { parser }.to change(Point, :count).by(1)
          expect(Point.last.lonlat.to_s).to eq('POINT (12.3411111 12.3411111)')
        end

        it 'stamps the per-import tracker id' do
          parser

          expect(Point.last.tracker_id).to eq("google-semantic-#{import.id}")
        end

        context 'when waypointPath is blank' do
          let(:file_name) { 'with_activitySegment_without_startLocation_without_waypointPath' }

          it 'does not create a point' do
            expect { parser }.not_to change(Point, :count)
          end
        end
      end

      context 'when startLocation is present' do
        let(:file_name) { 'with_activitySegment_with_startLocation' }

        it 'creates a point' do
          expect { parser }.to change(Point, :count).by(1)
          expect(Point.last.lonlat.to_s).to eq('POINT (12.3422222 12.3422222)')
        end

        it 'does not persist raw_data for imported points' do
          parser

          expect(Point.where(user_id: user.id).pluck(:raw_data).uniq).to eq([{}])
        end

        context 'with different timestamp formats' do
          context 'when timestamp is in ISO format' do
            let(:file_name) { 'with_activitySegment_with_startLocation_with_iso_timestamp' }

            it 'creates a point' do
              expect { parser }.to change(Point, :count).by(1)
              expect(Point.last.lonlat.to_s).to eq('POINT (12.3433333 12.3433333)')
            end
          end

          context 'when timestamp is in seconds format' do
            let(:file_name) { 'with_activitySegment_with_startLocation_timestamp_in_seconds_format' }

            it 'creates a point' do
              expect { parser }.to change(Point, :count).by(1)
              expect(Point.last.lonlat.to_s).to eq('POINT (12.3444444 12.3444444)')
            end
          end

          context 'when timestamp is in milliseconds format' do
            let(:file_name) { 'with_activitySegment_with_startLocation_timestamp_in_milliseconds_format' }

            it 'creates a point' do
              expect { parser }.to change(Point, :count).by(1)
              expect(Point.last.lonlat.to_s).to eq('POINT (12.3455555 12.3455555)')
            end
          end

          context 'when timestampMs is used' do
            let(:file_name) { 'with_activitySegment_with_startLocation_timestampMs' }

            it 'creates a point' do
              expect { parser }.to change(Point, :count).by(1)
              expect(Point.last.lonlat.to_s).to eq('POINT (12.3466666 12.3466666)')
            end
          end
        end
      end
    end

    context 'when placeVisit is present' do
      context 'when location with coordinates is present' do
        let(:file_name) { 'with_placeVisit_with_location_with_coordinates' }

        it 'creates a point' do
          expect { parser }.to change(Point, :count).by(1)
          expect(Point.last.lonlat.to_s).to eq('POINT (12.3477777 12.3477777)')
        end

        context 'with different timestamp formats' do
          context 'when timestamp is in ISO format' do
            let(:file_name) { 'with_placeVisit_with_location_with_coordinates_with_iso_timestamp' }

            it 'creates a point' do
              expect { parser }.to change(Point, :count).by(1)
              expect(Point.last.lonlat.to_s).to eq('POINT (12.3488888 12.3488888)')
            end
          end

          context 'when timestamp is in seconds format' do
            let(:file_name) { 'with_placeVisit_with_location_with_coordinates_with_seconds_timestamp' }

            it 'creates a point' do
              expect { parser }.to change(Point, :count).by(1)
              expect(Point.last.lonlat.to_s).to eq('POINT (12.3499999 12.3499999)')
            end
          end

          context 'when timestamp is in milliseconds format' do
            let(:file_name) { 'with_placeVisit_with_location_with_coordinates_with_milliseconds_timestamp' }

            it 'creates a point' do
              expect { parser }.to change(Point, :count).by(1)
              expect(Point.last.lonlat.to_s).to eq('POINT (12.3511111 12.3511111)')
            end
          end

          context 'when timestampMs is used' do
            let(:file_name) { 'with_placeVisit_with_location_with_coordinates_with_timestampMs' }

            it 'creates a point' do
              expect { parser }.to change(Point, :count).by(1)
              expect(Point.last.lonlat.to_s).to eq('POINT (12.3522222 12.3522222)')
            end
          end
        end
      end

      context 'when location with coordinates is blank' do
        let(:file_name) { 'with_placeVisit_without_location_with_coordinates' }

        it 'does not create a point' do
          expect { parser }.not_to change(Point, :count)
        end

        context 'when otherCandidateLocations is present' do
          let(:file_name) { 'with_placeVisit_without_location_with_coordinates_with_otherCandidateLocations' }

          it 'creates a point' do
            expect { parser }.to change(Point, :count).by(1)
            expect(Point.last.lonlat.to_s).to eq('POINT (12.3533333 12.3533333)')
          end
        end
      end
    end
  end
end
