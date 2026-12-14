import assert from "node:assert/strict"
import test from "node:test"
import vm from "node:vm"
import { strippedSource } from "./support/stripped_source.mjs"

const source = (await strippedSource("maps_maplibre/managers/replay_panel.js"))
  .replace("export class ReplayPanel", "class ReplayPanel")
  .concat("\nglobalThis.ReplayPanel = ReplayPanel\n")

const FRAME_MS = 1000 / 60
const DAY_START = Date.parse("2025-01-15T06:00:00Z")

// A browser clock and animation-frame queue the test advances by hand.
function harness() {
  const clock = { now: 0, pending: null }
  const context = {
    translate: () => "",
    ReplayManager: { formatMinuteToTime: () => "" },
    performance: { now: () => clock.now },
    requestAnimationFrame: (callback) => {
      clock.pending = callback
      return 1
    },
    cancelAnimationFrame: () => {
      clock.pending = null
    },
  }
  vm.runInNewContext(source, context)
  return { clock, ReplayPanel: context.ReplayPanel }
}

// One list of timestamps per recorded day, played in order.
function manager(days) {
  const pointDays = days.map((timestamps) =>
    timestamps.map((ms, i) => ({
      timestamp: new Date(ms).toISOString(),
      longitude: 13 + i * 0.0001,
      latitude: 52,
    })),
  )
  let day = 0
  return {
    getCurrentDay: () => String(day),
    getPointsForDay: (key) => pointDays[Number(key)],
    getTimestamp: (point) => point.timestamp,
    getCoordinates: (point) => ({ lon: point.longitude, lat: point.latitude }),
    minuteOfDay: (date) => date.getUTCHours() * 60 + date.getUTCMinutes(),
    canGoNext: () => day < pointDays.length - 1,
    nextDay: () => {
      day++
    },
  }
}

// Starts a replay of the points at the timestamps given, at the slider position
// (1 = 1x, 2 = 2x, 3 = 5x, 4 = 10x). Further days follow the first one.
function play(timestamps, sliderPosition, ...laterDays) {
  const { clock, ReplayPanel } = harness()
  const scrubber = { value: "0" }
  const panel = new ReplayPanel({
    controller: {
      hasReplayScrubberTarget: true,
      replayScrubberTarget: scrubber,
    },
  })
  panel.replayManager = manager([timestamps, ...laterDays])
  panel.initPlayback()
  panel.speedChange({ target: { value: String(sliderPosition) } })
  panel.startPlayback()

  return {
    panel,
    // Runs animation frames for `ms` of wall time; returns the points passed.
    run(ms, frameMs = FRAME_MS) {
      const startIndex = panel.replayPointIndex
      const end = clock.now + ms
      while (clock.now < end && clock.pending) {
        clock.now += frameMs
        const callback = clock.pending
        clock.pending = null
        callback()
      }
      return panel.replayPointIndex - startIndex
    },
    pause(ms) {
      clock.now += ms
    },
  }
}

function every(gapMs, count) {
  return Array.from({ length: count }, (_, i) => DAY_START + i * gapMs)
}

test("a dense recording replays ten times faster at 10x than at 1x", () => {
  const points = every(1000, 2000)
  const atOneX = play(points, 1).run(1000)
  const atTenX = play(points, 4).run(1000)

  assert.ok(atOneX > 0, "the marker moves at 1x")
  assert.ok(
    atTenX >= atOneX * 8,
    `10x passed ${atTenX} points, 1x passed ${atOneX}`,
  )
})

test("a sparse recording replays faster at 10x than at 1x", () => {
  const points = every(60 * 60 * 1000, 30)

  assert.equal(play(points, 1).run(3000), 0)
  assert.ok(play(points, 4).run(3000) >= 5)
})

test("a long gap is capped so the replay never stands still for long", () => {
  const points = every(60 * 60 * 1000, 30)

  assert.equal(play(points, 1).run(5500), 1)
})

test("changing the speed while playing takes effect at once", () => {
  const replay = play(every(1000, 5000), 1)
  const before = replay.run(1000)
  replay.panel.speedChange({ target: { value: "4" } })
  const after = replay.run(1000)

  assert.ok(after >= before * 8, `before ${before}, after ${after}`)
})

test("points that share a timestamp are passed without a pause", () => {
  const points = [DAY_START, DAY_START, DAY_START, ...every(1000, 100)]
  const replay = play(points, 1)
  replay.run(FRAME_MS)

  assert.ok(replay.panel.replayPointIndex >= 3)
})

test("a fast replay rolls over into the next day and stops at its end", () => {
  const nextDay = every(1000, 50).map((ms) => ms + 24 * 60 * 60 * 1000)
  const replay = play(every(1000, 50), 4, nextDay)
  replay.run(1000)

  assert.equal(replay.panel.replayManager.getCurrentDay(), "1")
  assert.equal(replay.panel.isPlaying, false)
})

test("returning to a hidden tab resumes instead of racing ahead", () => {
  const replay = play(every(1000, 5000), 1)
  replay.run(500)
  replay.pause(10 * 60 * 1000)

  // Ten minutes at 1x would pass 36,000 points; one resumed frame passes 15.
  assert.ok(replay.run(FRAME_MS) <= 20)
})

test("a device drawing only a few frames a second still moves the marker", () => {
  assert.ok(play(every(1000, 5000), 1).run(3000, 300) >= 30)
})

test("a fast replay that ends mid-frame shows the last point it reached", () => {
  // 100 points a second apart, from 05:59:30 to 06:01:09: one 250 ms frame at
  // 10x covers all of them and runs out of points.
  const points = every(1000, 100).map((ms) => ms - 30 * 1000)
  const replay = play(points, 4)
  replay.run(250, 250)

  assert.equal(replay.panel.isPlaying, false)
  assert.equal(replay.panel.scrubberMinute, 6 * 60 + 1)
  assert.deepEqual([...replay.panel._markerLngLat], [13 + 99 * 0.0001, 52])
  assert.equal(replay.panel._lastPlayheadMs, points.at(-1))
})
