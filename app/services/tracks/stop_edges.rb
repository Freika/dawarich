# frozen_string_literal: true

# Narrows the track breaks to the part of each stay that belongs to no track.
#
# Stop detection marks every sample within the stop radius of its recent past. That takes in
# the last steps to a place and the first ones away from it, and whole slow walks. Here
#
# - a stretch that travels further than the radius is movement, down to about 0.2 m/s, and
# - the arrival track runs on to the centre of a stay, where the departure track starts.
#
# After resolving arrival and departure, look for sustained walking within
# the remaining breaks. A walk can occupy the entire recording.
class Tracks::StopEdges
  Stay = Data.define(:first, :last, :center)

  CORE_METERS = 25
  # Movement is read from the mean positions of the minutes before and after a sample, so
  # position noise around one place cancels out.
  WINDOW_SECONDS = 5 * 60
  MIN_WINDOW_SAMPLES = 3
  WALKING_SPEED_MPS = (0.5..3.0)
  TRAVEL_METERS = 50

  def initialize(samples, breaks, radius_meters:, minimum_seconds:, route_gap_seconds:)
    @samples = samples
    @breaks = breaks
    @radius_meters = radius_meters
    @minimum_seconds = minimum_seconds
    @route_gap_seconds = route_gap_seconds
    @compact_walks = Tracks::CompactWalks.new(samples, radius_meters:, minimum_seconds:)
  end

  def call
    runs = breaks.sort.slice_when { |previous, index| index - previous > 1 }.map { |run| [run.first, run.last] }
    stays = runs.flat_map { |first, last| still_parts(first, last) }
                .map { |first, last| Stay.new(first:, last:, center: resting_place(first, last)) }

    stays.each_with_index.with_object(Set.new) do |(stay, position), kept|
      before = stays[position - 1] if position.positive?
      remaining = untracked(stay, before, stays[position + 1])
      kept.merge(@compact_walks.remaining_breaks(stay, remaining)) if remaining
    end
  end

  private

  attr_reader :samples, :breaks, :radius_meters, :minimum_seconds, :route_gap_seconds

  # The parts of a stop that stay in one place long enough to be one.
  def still_parts(first, last)
    travelling = travel_stretches(first, last)
    return [[first, last]] if travelling.empty?

    starts = [first, *travelling.map { |_, to| to + 1 }]
    ends = [*travelling.map { |from, _| from - 1 }, last]
    starts.zip(ends).select { |from, to| from <= to && timestamp(to) - timestamp(from) >= minimum_seconds }
  end

  def travel_stretches(first, last)
    earlier, later = window_means(first, last)
    known = earlier.each_index.map do |offset|
      next false if sparse_rest?(first + offset, first, last)

      from = earlier[offset]
      to = later[offset]
      meters(from, to) > TRAVEL_METERS if from && to
    end
    moving = known_nearby(known, first)
    moving.each_index.chunk_while { |offset, following| moving[offset] == moving[following] }
          .select { |offsets| moving[offsets.first] && travels?(offsets, earlier, later) }
          .map { |offsets| [first + offsets.first, first + offsets.last] }
  end

  # At the ends of a walk and between sparse reports a window has too few samples to tell. Only
  # a neighbour close in time answers for them: a rest with few reports must not become a walk.
  def known_nearby(known, first)
    before = carried(known.each_index, known, first)
    after = carried(known.each_index.reverse_each, known, first)

    known.each_index.map { |offset| [known[offset], before[offset], after[offset]].find { |flag| !flag.nil? } || false }
  end

  def carried(offsets, known, first)
    last_known = nil
    offsets.each_with_object({}) do |offset, flags|
      last_known = offset unless known[offset].nil?
      next if last_known.nil?

      seconds = (timestamp(first + offset) - timestamp(first + last_known)).abs
      flags[offset] = known[last_known] if seconds <= WINDOW_SECONDS
    end
  end

  def travels?(offsets, earlier, later)
    positions = offsets.filter_map { |offset| earlier[offset] || later[offset] }

    positions.any? { |position| meters(positions.first, position) > radius_meters }
  end

  # For every sample of the stop, the mean position of the window up to it and from it on.
  def window_means(first, last)
    from = to = first
    (first..last).map do |index|
      from += 1 while timestamp(index) - timestamp(from) > WINDOW_SECONDS
      to += 1 while to < last && timestamp(to + 1) - timestamp(index) <= WINDOW_SECONDS
      [mean(from, index), mean(index, to)]
    end.transpose
  end

  def untracked(stay, before, after)
    return (stay.first..stay.last) unless stay.center

    arriving = journey?(stay, before, -1)
    leaving = journey?(stay, after, 1)
    return (stay.first..stay.first) if leaving && moving_after_silence?(stay)
    return if arriving && leaving &&
              (continuous_walk?(stay) || @compact_walks.brief_pause?(stay, core_meters: CORE_METERS))

    arrival = arriving ? arrival_index(stay) : stay.first - 1
    departure = leaving ? departure_index(stay) : stay.last

    range = dwell_range(stay, arrival, departure)
    keep_moving_edges(stay, range, arriving, leaving)
  end

  def dwell_range(stay, arrival, departure)
    # Start conservatively when the estimated edges would consume most
    # of a stay. Only corroborated movement may reclaim those samples.
    total = timestamp(stay.last) - timestamp(stay.first)
    left = timestamp(departure) - timestamp([arrival + 1, departure].min)
    return (stay.first..stay.last) if left < minimum_seconds || left * 2 <= total

    (arrival + 1..departure)
  end

  # A break excludes the step ending at that index. The time at rest starts
  # at the last arrival fix, not at the first fix excluded from the track.
  def keep_moving_edges(stay, range, arriving, leaving)
    total = timestamp(stay.last) - timestamp(stay.first)
    return range if total < minimum_seconds && !(arriving && leaving && short_interruption?(stay))

    arrival = arriving && moving_edge(stay, stay.first - 1, stay.last, 1)
    departure = leaving && moving_edge(stay, stay.last + 1, stay.first, -1)
    first = arrival ? [range.begin, arrival + 1].max : range.begin
    last = departure ? [range.end, departure].min : range.end
    return range if first == range.begin && last == range.end

    # The window that triggered the stop includes the preceding fix.
    # Sometimes the breaks themselves span less than a visit. Keep a cut
    # across the interruption without discarding the observed steps.
    if total < minimum_seconds
      return range if first > last || timestamp(last) - timestamp(first - 1) >= minimum_seconds

      return (first..last)
    end

    # Reserve the minimum visit even when motion on both sides would
    # consume it. Split the spare time, letting either leg use time the
    # other does not need.
    start_at = timestamp([range.begin - 1, stay.first].max)
    end_at = timestamp(range.end)
    spare = end_at - start_at - minimum_seconds
    ahead = timestamp([first - 1, stay.first].max) - start_at
    back = end_at - timestamp(last)
    return (first..last) if ahead + back <= spare

    arrival_seconds = (spare / 2.0).clamp(spare - back, ahead)
    first -= 1 while first > range.begin && timestamp(first - 1) > start_at + arrival_seconds
    last += 1 while last < range.end && timestamp(last) < start_at + arrival_seconds + minimum_seconds
    (first..last)
  end

  def short_interruption?(stay)
    timestamp(stay.first) - timestamp(stay.first - 1) < minimum_seconds &&
      timestamp(stay.last + 1) - timestamp(stay.last) < minimum_seconds
  end

  # Follow a journey towards the resting place, from either side. Require
  # sustained progress, so a single GPS jump or a silent interval cannot
  # extend a track into a visit.
  def moving_edge(stay, start, limit, direction)
    index = start
    initial = meters(stay.center, samples[start][1..])
    return unless initial && initial > CORE_METERS

    (start + direction).step(limit, direction) do |following|
      break unless approaching?(stay, index, following)

      index = following
    end
    distance = meters(stay.center, samples[index][1..])
    return unless initial - distance > CORE_METERS
    return index if (index - start).abs >= 2

    # With one fix per minute only the final step may be inside the stay.
    # Require the preceding step of that journey to corroborate it.
    outside = start - direction
    return unless outside.between?(0, samples.size - 1)

    index if approaching?(stay, outside, start)
  end

  def approaching?(stay, index, following)
    seconds = (timestamp(following) - timestamp(index)).abs
    return false unless seconds.between?(1, 60)

    distance = meters(stay.center, samples[index][1..])
    nearer = meters(stay.center, samples[following][1..])
    return false unless distance && nearer && distance - nearer >= WALKING_SPEED_MPS.min * seconds
    return false if distance_between(index, following) > 2 * (distance - nearer)

    # The fix at the door may already report zero. In either direction
    # use the speed on the journey side of this step.
    speed = samples[index][3]
    return true if speed.nil?

    value = Float(speed, exception: false)
    value&.finite? && value >= WALKING_SPEED_MPS.min
  end

  # A phone can sleep for the whole visit. Its last fix before the silence
  # anchors the stop but lies outside the break range. Keep the break across
  # the silence, then start the next track as soon as motion resumes.
  def moving_after_silence?(stay)
    anchor = stay.first - 1
    return false if anchor.negative? || timestamp(stay.last) - timestamp(stay.first) >= minimum_seconds
    return false unless (timestamp(stay.first) - timestamp(anchor)).between?(minimum_seconds, route_gap_seconds)
    return false unless at_center?(stay, anchor) && at_center?(stay, stay.first)

    speeds = (stay.first..stay.last).map { |i| Float(samples[i][3], exception: false) }
    return true if speeds.all? { |speed| speed&.finite? && speed >= WALKING_SPEED_MPS.min }

    # Some loggers omit speed or supply only zeros. A full silence already
    # separates the journeys. Require a continuous walk out of the core
    # before keeping the first fixes after it.
    return false unless speeds.size >= 4
    return false unless speeds.all? { |speed| speed&.zero? } ||
                        (stay.first..stay.last).all? { |i| samples[i][3].nil? }

    distance_between(stay.first, stay.last)&.>(TRAVEL_METERS) && walking_path?(stay, TRAVEL_METERS)
  end

  # A walk can loop inside the radius between two legs of a journey. Require
  # observed walking pace throughout and respect any recorded speed. Alternating
  # fixes on either side of a stationary phone also accumulate distance, but
  # their two-step displacement collapses on each reversal.
  def continuous_walk?(stay)
    (stay.first..stay.last).each do |index|
      speed = samples[index][3]
      return false unless speed.nil? || WALKING_SPEED_MPS.cover?(speed.to_f)
    end

    walking_path?(stay, radius_meters)
  end

  def walking_path?(stay, minimum_distance)
    distance = 0.0
    previous = nil
    (stay.first...stay.last).each do |index|
      seconds = timestamp(index + 1) - timestamp(index)
      return false unless seconds.between?(1, 60)

      step = distance_between(index, index + 1)
      return false unless step && WALKING_SPEED_MPS.cover?(step / seconds)
      return false if previous && distance_between(index - 1, index + 1) <= [previous, step].max

      distance += step
      previous = step
    end
    distance > minimum_distance
  end

  def distance_between(first, last)
    return unless samples[first][1] && samples[first][2]

    meters(samples[first][1..], samples[last][1..])
  end

  # Whether the samples between the stay and the next one on that side lead away from it.
  # A moment outside the radius between two parts of the same stay is an outlier.
  def journey?(stay, neighbor, step)
    edge, limit = if step.positive?
                    [stay.last, neighbor&.first || samples.size]
                  else
                    [stay.first, neighbor&.last || -1]
                  end
    reached = edge
    away = false
    until reached + step == limit
      return away if recording_gap?(reached, reached + step)

      reached += step
      away ||= meters(stay.center, samples[reached][1..]).to_f > radius_meters
    end
    return away if neighbor.nil? || recording_gap?(reached, limit)

    away && !same_place?(stay, neighbor, (timestamp(limit) - timestamp(edge)).abs)
  end

  def same_place?(stay, neighbor, seconds)
    neighbor.center && seconds <= WINDOW_SECONDS && meters(stay.center, neighbor.center) <= radius_meters
  end

  def recording_gap?(index, following)
    (timestamp(following) - timestamp(index)).abs > route_gap_seconds
  end

  # The last sample of the arrival track.
  def arrival_index(stay)
    return stay.first - 1 if at_center?(stay, stay.first - 1)

    closest(stay, (stay.first..stay.last).take_while do |index|
      timestamp(index) - timestamp(stay.first) <= WINDOW_SECONDS
    end)
  end

  # The first sample of the departure track.
  def departure_index(stay)
    closest(stay, stay.last.downto(stay.first).take_while do |index|
      timestamp(stay.last) - timestamp(index) <= WINDOW_SECONDS
    end)
  end

  def closest(stay, approach)
    approach.find { |index| at_center?(stay, index) } ||
      approach.min_by { |index| meters(stay.center, samples[index][1..]) || Float::INFINITY }
  end

  def at_center?(stay, index)
    meters(stay.center, samples[index][1..])&.<=(CORE_METERS)
  end

  # Where the stay spent its time. A phone can report often on the way and rarely at rest, so
  # every sample counts for the time around it, not once. The report before the stop can be
  # the only one made at rest.
  def resting_place(first, last)
    first -= 1 if first.positive? && !recording_gap?(first - 1, first) && near?(first - 1, first)
    total = lon_sum = lat_sum = 0.0
    (first..last).each do |index|
      _, lon, lat = samples[index]
      next if lon.nil? || lat.nil?

      weight = 1 + timestamp([index + 1, last].min) - timestamp([index - 1, first].max)
      total += weight
      lon_sum += lon * weight
      lat_sum += lat * weight
    end

    [lon_sum / total, lat_sum / total] if total.positive?
  end

  def near?(index, other)
    samples[other][1] && samples[other][2] &&
      meters(samples[other][1..], samples[index][1..]).to_f <= radius_meters
  end

  def sparse_rest?(index, first, last)
    [index - 1, index + 1].any? do |other|
      other.between?(first, last) &&
        (timestamp(index) - timestamp(other)).abs.between?(WINDOW_SECONDS / 2, WINDOW_SECONDS) &&
        distance_between(index, other)&.<=(TRAVEL_METERS)
    end
  end

  def mean(first, last)
    count, lon, lat = sums[last + 1].zip(sums[first]).map { |upto, before| upto - before }
    # Two widely spaced reports can cover most of a window. The opposite window
    # and the full-radius travel check still have to corroborate movement.
    sparse = count == 2 && last == first + 1 && timestamp(last) - timestamp(first) >= WINDOW_SECONDS / 2
    [lon / count, lat / count] if count >= MIN_WINDOW_SAMPLES || sparse
  end

  def sums
    @sums ||= samples.each_with_object([[0, 0.0, 0.0]]) do |(_, lon, lat), sums|
      count, lon_sum, lat_sum = sums.last
      sums << (lon && lat ? [count + 1, lon_sum + lon, lat_sum + lat] : sums.last)
    end
  end

  def meters(center, position)
    Tracks::StationaryStops.meters_between(center, position)
  end

  def timestamp(index)
    samples[index][0]
  end
end
