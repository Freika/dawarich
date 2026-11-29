# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RegularRoutes::VariantGrouper do
  def group(ids, overlaps)
    described_class.new(ids, overlaps).call
  end

  it 'groups trips that share their corridor and leaves the rest alone' do
    overlaps = { [1, 2] => 0.9, [1, 3] => 0.85, [2, 3] => 0.95, [1, 4] => 0.2, [2, 4] => 0.1, [3, 4] => 0.3 }

    expect(group([1, 2, 3, 4], overlaps).map(&:sort)).to eq([[1, 2, 3], [4]])
  end

  it 'starts each group from the trip most others resemble' do
    overlaps = { [1, 2] => 0.9, [2, 3] => 0.9, [1, 3] => 0.5 }

    expect(group([1, 2, 3], overlaps).first.first).to eq(2)
  end

  it 'reads overlaps in either order of the pair' do
    expect(group([1, 2], { [2, 1] => 0.9 }).map(&:sort)).to eq([[1, 2]])
  end

  it 'adds the other trips to the group whose seed they resemble, or alone' do
    overlaps = { [1, 2] => 0.9, [3, 1] => 0.85, [3, 2] => 0.2, [4, 1] => 0.1, [4, 2] => 0.3 }

    groups = described_class.new([1, 2], overlaps).call(others: [3, 4])

    expect(groups.map(&:sort)).to eq([[1, 2, 3], [4]])
  end
end
