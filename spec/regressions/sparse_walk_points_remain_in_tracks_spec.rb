# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Sparse walk points remain in tracks' do
  it 'does not classify a continuous walk reported every three minutes as a stationary stop' do
    # Synthetic coordinates in the South Pacific, far from land.
    # A two-hour straight walk at 0.5 m/s covers 3,600 m with no recording gaps.
    latitude = -40.0
    meters_per_degree = 111_320 * Math.cos(latitude * Math::PI / 180)
    samples = (0..40).map do |step|
      [step * 180, -140.0 + step * 90 / meters_per_degree, latitude]
    end

    # A 200 m visit radius is also used to detect stationary track breaks.
    breaks = Tracks::StationaryStops.break_indexes(samples, [1800, 300], 200)

    expect(breaks).to be_empty
  end
end
