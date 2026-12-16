# frozen_string_literal: true

require 'rails_helper'

# The family live channel must hide points inside the sharer's Privacy Zones,
# as the /family page and the sharer's own live map already do.
RSpec.describe 'Family realtime broadcast respects Privacy Zones' do
  let(:family) { create(:family) }
  let(:sharer) { family.creator }
  let(:timestamp) { Time.zone.local(2026, 5, 20, 12, 0, 0).to_i }

  before do
    create(:family_membership, family: family, user: sharer, role: :owner)
    sharer.update_family_location_sharing!(true, duration: 'permanent')

    zone = create(:tag, :privacy_zone, user: sharer, privacy_radius_meters: 1000)
    home = create(:place, user: sharer, latitude: 52.444, longitude: 13.5, lonlat: 'POINT(13.5 52.444)')
    create(:tagging, tag: zone, taggable: home)
  end

  context 'when a single point is created' do
    it 'does not broadcast a point inside a Privacy Zone' do
      expect do
        create(:point, user: sharer, lonlat: 'POINT(13.5 52.444)', timestamp: timestamp)
      end.not_to have_broadcasted_to(family).from_channel(FamilyLocationsChannel)
    end

    it 'broadcasts a point outside every Privacy Zone' do
      expect do
        create(:point, user: sharer, lonlat: 'POINT(13.7 52.6)', timestamp: timestamp)
      end.to have_broadcasted_to(family).from_channel(FamilyLocationsChannel)
    end
  end

  context 'when points arrive through the bulk upsert path' do
    let(:results) do
      [
        { 'id' => 1, 'timestamp' => timestamp, 'latitude' => 52.444, 'longitude' => 13.5 },
        { 'id' => 2, 'timestamp' => timestamp + 60, 'latitude' => 52.6, 'longitude' => 13.7 }
      ]
    end
    let(:payloads) { [{ timestamp: timestamp }, { timestamp: timestamp + 60 }] }

    def broadcast
      Points::LiveBroadcaster.new(sharer.id, results, payloads).call
    end

    it 'does not broadcast the point inside the Privacy Zone' do
      expect { broadcast }.not_to have_broadcasted_to(family).from_channel(FamilyLocationsChannel)
                                                             .with(hash_including('latitude' => 52.444))
    end

    it 'broadcasts the point outside the Privacy Zone' do
      expect { broadcast }.to have_broadcasted_to(family).from_channel(FamilyLocationsChannel)
                                                         .with(hash_including('latitude' => 52.6, 'longitude' => 13.7))
    end
  end
end
