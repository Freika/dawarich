# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Exploration::Geography do
  # Uses the shipped boundary files; the install raises on any invalid or empty land.
  it 'installs the shipped countries, cities and parks' do
    dataset = described_class.install!

    expect(described_class.current).to eq(dataset)
    expect(Exploration::Territory.where(dataset_id: dataset.id).group(:kind).count)
      .to include('city' => 30, 'park' => 6)
  end

  it 'gets a new VERSION whenever a boundary file changes' do
    digests = %w[lib/assets/exploration/checksums.json lib/assets/achievement_collections/checksums.json]
              .map { |path| Digest::SHA256.file(Rails.root.join(path)).hexdigest }

    # Existing instances reinstall boundaries only when VERSION changes: bump it, then update these digests.
    expect([described_class::VERSION, *digests]).to eq(
      %w[natural-earth-5.1.2-collections-20261101-v1
         822c97326d8b0feb75b6d64abc3a31193fe15dacbb00ed8c7f27ae40fb04c1de
         7c5bf84b5109c708e8f5684cb89e7a470cb6e61832cc6dd2e4079e7a28383646]
    )
  end
end
