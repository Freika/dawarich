# frozen_string_literal: true

# Remove only those track breaks explained by sustained walking inside
# the visit radius. Sampling is for detection only, never for output.
class Tracks::CompactWalks
  Observation = Data.define(:from, :to, :time, :position)

  SAMPLE_SECONDS = 30
  MAX_EDGE_ALLOWANCE_METERS = 5
  # Allow slow walks where the chord between sparse fixes understates speed.
  WALKING_SPEED_MPS = (0.4..3.0)
  MIN_STEPS = 3

  def initialize(samples, radius_meters:, minimum_seconds:)
    @samples = samples
    @radius_meters = radius_meters
    @minimum_seconds = minimum_seconds
    @evidence_seconds = [minimum_seconds, Tracks::StationaryStops::MIN_VISIT_STOP_SECONDS].min
  end

  # A break at i excludes the step from i-1 to i. Only remove breaks:
  # recomputing stay centres here can cut a previously valid approach short.
  def remaining_breaks(stay, range)
    walks = walking_intervals(stay.first, stay.last)
    return range if walks.empty?

    starts = [stay.first, *walks.map { |_, to| to + 1 }]
    ends = [*walks.map { |from, _| from }, stay.last]
    starts.zip(ends).flat_map do |from, to|
      next [] if from > to

      elapsed = time(to) - time([from - 1, 0].max)
      next [] if elapsed < minimum_seconds && (from..to).all? { |i| walking_speed?(i) }

      ([from, range.begin].max..[to, range.end].min).to_a
    end
  end

  private

  attr_reader :samples, :radius_meters, :minimum_seconds, :evidence_seconds

  def walking_intervals(first, last)
    # The first break excludes the step from the preceding fix. Include
    # that fix as evidence, without stepping across a possible visit.
    first -= 1 if first.positive? && time(first) - time(first - 1) < minimum_seconds
    # Split the evidence, not the stay used to compute arrival and departure.
    (first..last).slice_when { |a, b| time(b) - time(a) >= minimum_seconds }.flat_map do |section|
      walks_in_recording(section.first, section.last)
    end
  end

  def walks_in_recording(first, last)
    # Keep short legs around a sustained walk, but never borrow evidence
    # across an interval long enough for a visit.
    runs = forward_runs(first, last)
    groups = runs.slice_when { |left, right| time(right.first.from) - time(left.last.to) >= minimum_seconds }
    groups.flat_map do |group|
      next [] unless group.any? { |start, finish| time(finish.to) - time(start.from) >= evidence_seconds }

      group.map { |start, finish| [boundary(start, :departure), boundary(finish, :arrival)] }
    end
  end

  def walking_speed?(index)
    speed = samples[index][3]
    speed.nil? || WALKING_SPEED_MPS.cover?(speed.to_f)
  end

  def forward_runs(first, last)
    walks = []
    start = previous = before = nil
    distance = coherent = total = 0.0
    steps = 0

    observations(first, last) do |current|
      length = previous && current && meters(previous, current)
      total += length if length
      step = length && walking_step?(previous, current, length) ? length : nil
      if !step || (before && reversal?(before, previous, current, step))
        if steps >= MIN_STEPS && distance > radius_meters
          walks << [start, previous]
          coherent += distance
        end
        start = step ? previous : current
        distance = 0.0
        steps = 0
      end
      if step
        distance += step
        steps += 1
      end
      before = step ? previous : nil
      previous = current
    end
    # A stationary phone can make a few plausible steps by chance. If
    # most movement is scattered, require independent speed evidence.
    walks.select! { |start, finish| (start.from..finish.to).any? { |i| samples[i][3] } } if coherent * 2 < total
    walks
  end

  # Scan from the stop towards the walk, allowing for the scatter of
  # the surrounding stationary fixes rather than a single GPS reading.
  def boundary(observation, side)
    index, step = side == :arrival ? [observation.to, -1] : [observation.from, 1]
    center, radius = rest_area(index, -step)
    while (index + step).between?(0, samples.size - 1)
      neighbor = index + step
      seconds = (time(index) - time(neighbor)).abs
      break if seconds >= minimum_seconds

      distance = Tracks::StationaryStops.meters_between(center, samples[neighbor][1..])
      allowance = [seconds * WALKING_SPEED_MPS.min, MAX_EDGE_ALLOWANCE_METERS].min
      break unless distance && (distance <= radius || (radius.positive? && distance < allowance))

      index = neighbor
    end
    index
  end

  def rest_area(index, step)
    fixes = []
    cursor = index + step
    while cursor.between?(0, samples.size - 1)
      elapsed = (time(index) - time(cursor)).abs
      break if elapsed > evidence_seconds / 2

      fixes << samples[cursor][1, 2] if elapsed >= SAMPLE_SECONDS && samples[cursor][1] && samples[cursor][2]
      cursor += step
    end
    fallback = [samples[index][1, 2], 0]
    return fallback if fixes.size < MIN_STEPS

    bounds = fixes.transpose.map(&:minmax)
    center = bounds.map { |low, high| (low + high) / 2.0 }
    radius = Tracks::StationaryStops.meters_between(center, bounds.map(&:last))
    return fallback if radius > SAMPLE_SECONDS * WALKING_SPEED_MPS.min

    [center, radius + 0.1]
  end

  # Average frequent fixes before measuring motion: GPS noise can be larger
  # than a single step. Missing positions and explicit stops end the run.
  def observations(first, last)
    index = first
    while index <= last
      unless usable?(index)
        yield nil
        index += 1
        next
      end

      from = index
      seconds = lon = lat = 0.0
      while index <= last && time(index) - time(from) < SAMPLE_SECONDS && usable?(index)
        seconds += time(index)
        lon += samples[index][1]
        lat += samples[index][2]
        index += 1
      end
      count = index - from
      yield Observation.new(from, index - 1, seconds / count, [lon / count, lat / count])
    end
    yield nil
  end

  def usable?(index)
    samples[index][1] && samples[index][2] && walking_speed?(index)
  end

  def walking_step?(previous, current, length)
    seconds = current.time - previous.time
    seconds.positive? && seconds < minimum_seconds && WALKING_SPEED_MPS.cover?(length / seconds)
  end

  # Alternating GPS fixes accumulate distance but make no forward progress.
  def reversal?(before, previous, current, step)
    meters(before, current) <= [meters(before, previous), step].max
  end

  def meters(left, right)
    Tracks::StationaryStops.meters_between(left.position, right.position)
  end

  def time(index)
    samples[index][0]
  end
end
