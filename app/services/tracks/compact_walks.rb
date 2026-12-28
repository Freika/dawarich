# frozen_string_literal: true

# Remove only those track breaks explained by sustained walking inside
# the visit radius. Sampling is for detection only, never for output.
class Tracks::CompactWalks
  Observation = Data.define(:from, :to, :time, :position)

  SAMPLE_SECONDS = 30
  EDGE_STEP_SECONDS = 15
  MAX_EDGE_ALLOWANCE_METERS = 5
  # Allow slow walks where the chord between sparse fixes understates speed.
  WALKING_SPEED_MPS = (0.4..3.0)
  MAX_REST_RADIUS_METERS = SAMPLE_SECONDS * WALKING_SPEED_MPS.min
  REST_EDGE_TOLERANCE_METERS = MAX_REST_RADIUS_METERS + 0.1
  MIN_STEPS = 3
  STEADY_PACE_MPS = (1.0..2.0)

  def initialize(samples, radius_meters:, minimum_seconds:)
    @samples = samples
    @radius_meters = radius_meters
    @minimum_seconds = minimum_seconds
    @evidence_seconds = [minimum_seconds, Tracks::StationaryStops::MIN_VISIT_STOP_SECONDS].min
  end

  # A break at i excludes the step from i-1 to i. Only remove breaks:
  # recomputing stay centres here can cut a previously valid approach short.
  def remaining_breaks(stay, range)
    first = [range.begin - 1, 0].max
    if continuous_route?(first, range.end)
      # The first moving fix can be the first report after a silent visit.
      return [first] if first.positive? && time(first) - time(first - 1) >= minimum_seconds

      return []
    end

    breaks = breaks_outside_walks(stay, range)
    # For a short interruption, a reclaimed edge can be part of the
    # evidence for the rest of the walk. Only remove remaining breaks.
    evidence = time(stay.last) - time(stay.first) < minimum_seconds ? (stay.first..stay.last) : range
    return breaks if evidence.size < MIN_STEPS

    # A short walk between rests may never reach the five-minute evidence
    # window. Only recover its own steps, without joining either rest.
    indexes = [evidence.begin - 1, 0].max..evidence.end
    runs = indexes.chunk_while { |i, j| measured_step?(i, j) }.select { |run| run.size > MIN_STEPS }
    moving = runs.flat_map { |run| measured_walk?(run) ? run.drop(1) : [] }
    moving = crossing_steps(runs, range) if moving.empty? && breaks == range && runs.size >= 2
    runs.each { |run| moving.concat(run.drop(1)) if steady_arc?(run, range) }
    moving.empty? ? breaks : breaks.to_a - moving
  end

  # The visit radius includes part of each walking leg. When both legs
  # are visible, measure the pause between them, including GPS scatter.
  def brief_pause?(stay, core_meters:)
    arrival = walking_edge(stay.first, stay.last, 1)
    return false unless arrival

    departure = walking_edge(stay.last, stay.first, -1)
    return false unless departure && departure > arrival

    elapsed = time(departure) - time(arrival)
    return false if possible_pause_duration(arrival, departure) >= minimum_seconds
    return false unless distance_between(stay.first, arrival) > core_meters &&
                        distance_between(departure, stay.last) > core_meters

    # Some phones send no fixes indoors. Both ends of a short gap
    # at the same place can belong to a continuous walk.
    return true if departure == arrival + 1 && distance_between(arrival, departure) <= core_meters
    return true if short_turn?(stay, arrival, departure, core_meters)
    return false if departure - arrival < MIN_STEPS

    # With GPS scatter either end can be off by one sample. Require a
    # tighter cluster if those two intervals could make this a full visit.
    near_threshold = elapsed + 2 * EDGE_STEP_SECONDS >= minimum_seconds ||
                     time(departure + 1) - time(arrival - 1) >= minimum_seconds
    tolerance = near_threshold ? pause_tolerance(arrival, departure) : core_meters
    (arrival...departure).all? do |i|
      (time(i + 1) - time(i)).between?(1, 60) && distance_between(arrival, i + 1)&.<=(tolerance)
    end
  end

  private

  attr_reader :samples, :radius_meters, :minimum_seconds, :evidence_seconds

  # A circuit can stay entirely inside a visit. Window means cancel
  # on a loop, and displacement from the start can be zero. Check the
  # original steps across the whole break before treating it as dwell.
  def continuous_route?(first, last)
    return false if last - first < 10

    total = 0.0
    forward = 0
    sparse = false
    previous = nil
    (first...last).each do |i|
      seconds = time(i + 1) - time(i)
      return false unless seconds.between?(1, 60)

      step = distance_between(i, i + 1)
      return false unless step && step > MAX_EDGE_ALLOWANCE_METERS && step >= seconds * 0.2
      return false if step > seconds * WALKING_SPEED_MPS.max && !matches_speed?(i + 1, step / seconds)

      sparse ||= seconds > SAMPLE_SECONDS

      if previous
        chord = distance_between(i - 1, i + 1)
        return false if chord < (previous + step) / 2

        forward += 1 if chord >= (previous + step) * 0.8
      end
      total += step
      previous = step
    end
    return false if forward < (last - first - 1) * 0.8
    return total >= Tracks::StationaryStops::DEFAULT_RADIUS_METERS unless sparse

    sustained_walk?(first, last)
  end

  # Distance-based loggers may report only when moving. Count elapsed
  # time at walking pace, not the number of fixes claiming movement.
  # Keep a break if the remaining time could contain a full visit.
  def sustained_walk?(first, last)
    elapsed = time(last) - time(first)
    walking = (first...last).sum do |i|
      seconds = time(i + 1) - time(i)
      pace = distance_between(i, i + 1) / seconds
      recorded_walking_speed?(i + 1) && WALKING_SPEED_MPS.cover?(pace) ? seconds : 0
    end
    return false if walking * 2 <= elapsed || elapsed - walking >= minimum_seconds

    (first..last).any? { |i| distance_between(first, i) > radius_meters || distance_between(last, i) > radius_meters }
  end

  def matches_speed?(index, observed)
    reported = Float(samples[index][3], exception: false)
    reported&.positive? && observed.between?(reported * 0.6, reported * 1.4)
  end

  # A sharp turn can end both walking legs just short of an indoor gap.
  # Allow a few nearby fixes only when even the neighbouring steps and
  # two sampling intervals could not bring the pause up to a visit.
  def short_turn?(stay, arrival, departure, core_meters)
    return false if departure - arrival > MIN_STEPS
    return false if time(departure + 1) - time(arrival - 1) + 2 * EDGE_STEP_SECONDS >= minimum_seconds

    first = [stay.first - 1, 0].max
    last = [stay.last + 1, samples.size - 1].min
    return false if (first...last).any? { |i| time(i + 1) - time(i) >= minimum_seconds }

    # After a U-turn the first fix can already be back on the approach.
    if departure == arrival + 1
      return recorded_walking_speed?(arrival) && recorded_walking_speed?(departure) &&
             distance_between(arrival - 1, departure)&.<=(core_meters)
    end

    (arrival + 1..departure).all? { |i| distance_between(arrival, i)&.<=(core_meters) }
  end

  def breaks_outside_walks(stay, range)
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

  # A single slow step can split a crossing into two short runs. Both
  # must show walking on their own and progress in the same direction.
  # Reserve a full visit on each side before starting a separate track.
  def crossing_steps(runs, range)
    start = [range.begin - 1, 0].max
    runs.each_cons(2) do |left, right|
      next unless left.last + 1 == right.first
      next if time(left.first) - time(start) < minimum_seconds || time(range.end) - time(right.last) < minimum_seconds

      seconds = time(right.first) - time(left.last)
      next unless seconds.between?(1, 60)

      step = distance_between(left.last, right.first)
      next unless step > MAX_EDGE_ALLOWANCE_METERS && step < WALKING_SPEED_MPS.min * seconds

      crossing = left + right
      next unless measured_walk?(crossing)

      distances = crossing.map { |i| distance_between(left.first, i) }
      return crossing.drop(1) if distances.each_cons(2).all? { |a, b| a < b }
    end
    []
  end

  # Both the recorder and the positions must show walking pace. Reject
  # isolated jumps, backtracking and movement confined to one radius.
  def measured_step?(first, last)
    seconds = time(last) - time(first)
    return false unless seconds.between?(1, 60)
    return false unless recorded_walking_speed?(first) && recorded_walking_speed?(last)

    distance = distance_between(first, last)
    distance && WALKING_SPEED_MPS.cover?(distance / seconds)
  end

  def recorded_walking_speed?(index)
    speed = samples[index][3]
    speed && WALKING_SPEED_MPS.cover?(Float(speed, exception: false))
  end

  # A curved walk can cover more than 100 m without leaving the visit.
  # Recover only its own steps. Smoothed GPS drift can also look like a
  # curve, so require a steady pace and corroboration from the recorder.
  # Leave a full stop on each side so a late stop detection cannot
  # attach this walk to an arrival still being built in realtime.
  def steady_arc?(run, range)
    start = [range.begin - 1, 0].max
    return false if time(run.first) - time(start) < minimum_seconds
    return false if time(range.end) - time(run.last) < minimum_seconds
    return false if time(run.last) - time(run.first) < 60
    return false if distance_between(run.first, run.last) < Tracks::StopEdges::TRAVEL_METERS
    return false unless continuous_route?(run.first, run.last)

    confirmed = run.each_cons(2).count do |i, j|
      pace = distance_between(i, j) / (time(j) - time(i))
      return false unless STEADY_PACE_MPS.cover?(pace)

      STEADY_PACE_MPS.cover?(Float(samples[j][3], exception: false)) && matches_speed?(j, pace)
    end
    confirmed >= (run.size - 1) * 0.8
  end

  def measured_walk?(run)
    net = distance_between(run.first, run.last)
    return false unless net > radius_meters
    return false unless WALKING_SPEED_MPS.cover?(net / (time(run.last) - time(run.first)))

    run.each_cons(2).sum { |i, j| distance_between(i, j) } <= 1.5 * net
  end

  # When speed confirms both transitions, ordinary stationary GPS drift
  # does not make the walking intervals part of the pause.
  def pause_tolerance(arrival, departure)
    moving_edges = [arrival, departure + 1].all? do |i|
      WALKING_SPEED_MPS.cover?(Float(samples[i][3], exception: false))
    end
    still_edges = [arrival + 1, departure].all? do |i|
      (0...WALKING_SPEED_MPS.min).cover?(Float(samples[i][3], exception: false))
    end

    moving_edges && still_edges ? REST_EDGE_TOLERANCE_METERS : MAX_EDGE_ALLOWANCE_METERS
  end

  def possible_pause_duration(arrival, departure)
    time(rest_edge(departure, 1)) - time(rest_edge(arrival, -1))
  end

  def rest_edge(index, direction)
    edge = index
    while (edge + direction).between?(0, samples.size - 1)
      neighbor = edge + direction
      break if samples[[edge, neighbor].max][3]
      break unless distance_between(index, neighbor)&.<=(REST_EDGE_TOLERANCE_METERS)

      edge = neighbor
    end
    edge
  end

  # Walk inwards from either end. A single GPS jump is not a walking leg.
  def walking_edge(start, limit, direction)
    index = start
    before = previous = nil
    steps = 0
    (start + direction).step(limit, direction) do |following|
      # Check every reported speed, but let movement accumulate beyond
      # the GPS noise floor before testing distance and direction.
      break unless walking_speed?(direction.positive? ? following : following + 1)

      seconds = (time(following) - time(index)).abs
      next if seconds < EDGE_STEP_SECONDS && following != limit
      break unless seconds.between?(1, 60)

      step = distance_between(index, following)
      break unless step && WALKING_SPEED_MPS.cover?(step / seconds)
      break if previous && distance_between(before, following) <= [previous, step].max

      steps += 1
      previous = step
      before = index
      index = following
    end
    return if steps < 2

    edge = boundary(index, -direction)
    edge if (edge - start) * direction >= 2
  end

  def distance_between(first, last)
    return unless samples[first][1] && samples[first][2]

    Tracks::StationaryStops.meters_between(samples[first][1..], samples[last][1..])
  end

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

      group.map { |start, finish| [boundary(start.from, 1), boundary(finish.to, -1)] }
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
  def boundary(index, step)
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
    return fallback if radius > MAX_REST_RADIUS_METERS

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
