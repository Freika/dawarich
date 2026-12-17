import assert from "node:assert/strict"
import test from "node:test"

import { TrackGeometryMode } from "../../app/javascript/maps_maplibre/managers/track_geometry_mode.js"

const original = {
  type: "LineString",
  coordinates: [
    [13.4, 52.5],
    [13.41, 52.51],
  ],
}
const matched = {
  type: "MultiLineString",
  coordinates: [
    [
      [13.4, 52.5],
      [13.405, 52.506],
      [13.41, 52.51],
    ],
  ],
}

function setup({ selectedId = 7, response } = {}) {
  const requests = []
  const selections = []
  const layer = {
    selectedFeature: { properties: { id: selectedId } },
    setSelectedTrack(feature, options) {
      selections.push({ feature, options })
    },
  }
  const api = {
    fetchTrackWithSegments: async (trackId, options) => {
      requests.push({ trackId, ...options })
      return (
        response?.(options) ?? {
          type: "Feature",
          geometry: options.geometry === "display" ? matched : original,
          properties: {
            id: 7,
            ...(options.geometry === "compare"
              ? { original_geometry: original, matched_geometry: matched }
              : {}),
          },
        }
      )
    },
  }
  const mode = new TrackGeometryMode({
    api,
    getTracksLayer: () => layer,
    getRange: () => ({ startAt: "2026-10-01", endAt: "2026-10-02" }),
  })
  return { mode, requests, selections, layer }
}

test("matched mode draws the display geometry without a comparison overlay", async () => {
  const { mode, requests, selections } = setup()

  await mode.apply("7", "matched")

  assert.equal(requests[0].geometry, "display")
  assert.equal(requests[0].startAt, "2026-10-01")
  assert.deepEqual(selections[0].feature.geometry, matched)
  assert.equal(selections[0].options.compareGeometry, undefined)
})

test("original mode draws the recorded geometry", async () => {
  const { mode, requests, selections } = setup()

  await mode.apply("7", "original")

  assert.equal(requests[0].geometry, "original")
  assert.deepEqual(selections[0].feature.geometry, original)
})

test("compare mode supplies the matched route and recorded comparison geometry", async () => {
  const { mode, requests, selections } = setup()

  await mode.apply("7", "compare")

  assert.equal(requests[0].geometry, "compare")
  assert.deepEqual(selections[0].feature.geometry, matched)
  assert.deepEqual(selections[0].options.compareGeometry, original)
})

test("a response for a track that is no longer selected is dropped", async () => {
  const { mode, selections, layer } = setup()
  const pending = mode.apply("7", "compare")
  layer.selectedFeature = { properties: { id: 8 } }
  await pending
  assert.equal(selections.length, 0)
})

test("an explicit click in a previously open card reselects its track", async () => {
  const { mode, selections } = setup({ selectedId: 8 })
  await mode.apply("7", "compare")
  assert.equal(selections[0].feature.properties.id, 7)
  assert.equal(selections[0].options.preserveSegments, false)
})

test("a stale match cannot claim that Compare was displayed", async () => {
  const { mode, selections } = setup({
    response: () => ({
      type: "Feature",
      geometry: original,
      properties: { id: 7, map_matching_available: false },
    }),
  })

  assert.equal(await mode.apply("7", "compare"), undefined)
  assert.equal(selections.length, 0)
})

test("only the latest of overlapping mode switches is drawn", async () => {
  let releaseFirst
  const firstResponse = new Promise((resolve) => {
    releaseFirst = resolve
  })
  const { mode, selections } = setup({
    response: (options) =>
      options.geometry === "compare"
        ? firstResponse
        : { type: "Feature", geometry: original, properties: { id: 7 } },
  })

  const first = mode.apply("7", "compare")
  await mode.apply("7", "original")
  releaseFirst({
    type: "Feature",
    geometry: original,
    properties: {
      id: 7,
      original_geometry: original,
      matched_geometry: matched,
    },
  })
  await first

  assert.equal(selections.length, 1)
  assert.deepEqual(selections[0].feature.geometry, original)
})
