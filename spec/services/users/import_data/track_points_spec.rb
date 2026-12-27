# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::ImportData::TrackPoints do
  subject(:registry) { described_class.new(user) }

  let(:user) { create(:user) }
  let(:track) { create(:track, user:) }
  let(:point) { { 'timestamp' => track.start_at.to_i, 'track_reference' => 'ref' } }

  it 'resolves only explicit in-window membership from the current restore' do
    registry.register('ref', track)
    expect(registry.resolve(point)).to eq(track.id)
    expect(registry.resolve(point.except('track_reference'))).to be_nil
    expect(registry.resolve(point.merge('timestamp' => track.end_at.to_i + 1))).to be_nil
    expect(registry.resolve(point.merge('anomaly' => true))).to be_nil
    expect(described_class.new(user).resolve(point)).to be_nil
  end

  it 'rejects foreign tracks and ambiguous references' do
    registry.register('ref', create(:track))
    expect(registry.resolve(point)).to be_nil
    registry.register('ref', track)
    registry.register('ref', track)
    expect(registry.resolve(point)).to be_nil
  end
end
