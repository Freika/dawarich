# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::ImportData::TrackPoints do
  let(:user) { create(:user) }
  let(:since) { Time.zone.parse('2026-10-20 12:00:00') }
  let(:restored_track) do
    create(:track, user:, start_at: Time.zone.at(1_000), end_at: Time.zone.at(2_000), created_at: since + 1.second)
  end

  it 'leaves points already linked to another track where they are' do
    other_track = create(:track, user:, start_at: Time.zone.at(500), end_at: Time.zone.at(1_500),
                                 created_at: since - 1.day)
    linked = create(:point, user:, track: other_track, timestamp: 1_200)
    restored_track

    described_class.new(user, since:).call

    expect(linked.reload.track_id).to eq(other_track.id)
  end

  it 'does not link points to tracks that existed before the restore' do
    restored_track
    old_track = create(:track, user:, start_at: Time.zone.at(5_000), end_at: Time.zone.at(6_000),
                               created_at: since - 1.day)
    point = create(:point, user:, timestamp: 5_500)

    described_class.new(user, since:).call

    expect(point.reload.track_id).to be_nil
    expect(old_track.points).to be_empty
  end

  it 'ignores another user\'s points in the same time window' do
    restored_track
    stranger_point = create(:point, user: create(:user), timestamp: 1_500)

    described_class.new(user, since:).call

    expect(stranger_point.reload.track_id).to be_nil
  end

  it 'links a point on a shared boundary to the earlier track' do
    first = restored_track
    second = create(:track, user:, start_at: Time.zone.at(2_000), end_at: Time.zone.at(3_000),
                            created_at: since + 1.second)
    boundary = create(:point, user:, timestamp: 2_000)

    described_class.new(user, since:).call

    expect(boundary.reload.track_id).to eq(first.id)
    expect(second.points).to be_empty
  end
end
