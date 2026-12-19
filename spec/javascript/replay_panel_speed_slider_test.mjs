import assert from "node:assert/strict"
import test from "node:test"
import vm from "node:vm"
import { strippedSource } from "./support/stripped_source.mjs"

const source = (await strippedSource("maps_maplibre/managers/replay_panel.js"))
  .replace("export class ReplayPanel", "class ReplayPanel")
  .concat("\nglobalThis.ReplayPanel = ReplayPanel\n")

const context = { translate: (key) => key }
vm.runInNewContext(source, context)

function durationForGap(gapSeconds, sliderValue) {
  const panel = new context.ReplayPanel({ controller: {} })
  panel.replayManager = {
    getTimestamp: (point) => point.timestamp,
  }
  const speeds = [1, 2, 5, 10]
  panel.replaySpeed = speeds[sliderValue - 1]
  const start = { timestamp: 1700000000 }
  const end = { timestamp: 1700000000 + gapSeconds }
  return panel.segmentDurationMs(start, end)
}

test("replay speed slider changes the pace when segments hit the duration cap", () => {
  const gap = 15 * 60
  assert.equal(durationForGap(gap, 2), 4000)
  assert.equal(durationForGap(gap, 1), 8000)
  assert.equal(durationForGap(gap, 3), 1600)
  assert.equal(durationForGap(gap, 4), 800)
})

test("replay speed slider changes the pace when segments hit the duration floor", () => {
  const gap = 3
  assert.equal(durationForGap(gap, 2), 50)
  assert.equal(durationForGap(gap, 1), 100)
  assert.equal(durationForGap(gap, 4), 10)
})

test("segments within the limits keep their previous pacing", () => {
  assert.equal(durationForGap(120, 1), 2000)
  assert.equal(durationForGap(120, 2), 1000)
  assert.equal(durationForGap(120, 3), 400)
  assert.equal(durationForGap(120, 4), 200)
})
