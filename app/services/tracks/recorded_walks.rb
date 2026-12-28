# frozen_string_literal: true

# Inside a stay a short walk can be smaller than the visit radius. Use
# phone activity or measured headings to distinguish it from GPS scatter.
class Tracks::RecordedWalks
  MAX_INTERVAL_SECONDS = 60
  MIN_CONFIRMATIONS = 3

  def initialize(samples)
    @samples = samples
  end

  def steps
    confirmed = (1...samples.size).select { |i| moving?(i) }
    confirmed.slice_when { |a, b| interrupted?(a, b) }.flat_map do |run|
      next [] if run.size < MIN_CONFIRMATIONS || run.size * 2 <= run.last - run.first + 1
      next [] unless run.count { |i| confident?(i) } >= 2
      # Activity alone can be a stale label, even across many fixes.
      next [] unless run.any? { |i| walking_speed?(i) }
      next [] unless travels?(run.first - 1, run.last)

      (run.first..run.last).to_a
    end
  end

  private

  attr_reader :samples

  # Measure the span, not the sum of steps, which grows with jitter.
  # A walk can double back before it ends.
  def travels?(first, last)
    east = (first..last).minmax_by { |i| samples[i][1] }
    north = (first..last).minmax_by { |i| samples[i][2] }
    (east + north).combination(2).any? do |a, b|
      distance(a, b) - samples[a][4].to_f - samples[b][4].to_f >= Tracks::StopEdges::CORE_METERS
    end
  end

  def walking_speed?(index)
    Tracks::CompactWalks::WALKING_SPEED_MPS.cover?(Float(samples[index][3], exception: false))
  end

  def confident?(index)
    activity?(index, 'walking') || samples[index][6].to_f <= 90
  end

  def activity?(index, name)
    motion = samples[index][7]
    motion.is_a?(Array) && motion.include?(name)
  end

  # Allow up to two missed headings, only with continuous positions.
  def interrupted?(left, right)
    return false if right == left + 1

    right - left > 3 || samples[right][0] - samples[left][0] > MAX_INTERVAL_SECONDS ||
      (left + 1...right).any? { |index| !plausible?(index) }
  end

  def distance(left, right)
    Tracks::StationaryStops.meters_between(samples[left][1, 2], samples[right][1, 2])
  end

  def plausible?(index)
    previous = samples[index - 1]
    current = samples[index]
    elapsed = current[0] - previous[0]
    return false unless elapsed.between?(1, MAX_INTERVAL_SECONDS)
    return false unless reliable?(index - 1) && reliable?(index)

    (distance(index - 1, index) / elapsed).between?(0.2, Tracks::CompactWalks::WALKING_SPEED_MPS.max)
  end

  def reliable?(index)
    _, lon, lat, _, accuracy = samples[index]
    lon && lat && accuracy.to_f.between?(1, Tracks::StopEdges::CORE_METERS) && !activity?(index, 'stationary')
  end

  def moving?(index)
    _, lon, lat, speed, _, course, error = samples[index]
    walking = activity?(index, 'walking')
    return false unless course || walking
    return false unless plausible?(index)

    # A phone can report steps while the wearer stays in one place.
    # Negative speed is an unavailable reading on some recorders.
    reported = Float(speed, exception: false)
    return false if reported && (0...Tracks::CompactWalks::WALKING_SPEED_MPS.min).cover?(reported)
    return true if walking
    return false unless course && error && course.to_f.between?(0, 360) && error.to_f.positive? && error.to_f < 180
    return false unless Tracks::CompactWalks::WALKING_SPEED_MPS.cover?(reported)

    _, x, y = samples[index - 1]
    bearing = Math.atan2((lon - x) * Math.cos(lat * Math::PI / 180), lat - y) * 180 / Math::PI
    ((bearing - course.to_f + 180) % 360 - 180).abs <= 60
  end
end
