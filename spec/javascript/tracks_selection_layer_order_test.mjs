import assert from "node:assert/strict"
import test from "node:test"
import { TileExclusions } from "maps_maplibre/editing/tile_exclusions"
import { TracksLayer } from "maps_maplibre/layers/tracks_layer"
import { TracksMvtLayer } from "maps_maplibre/layers/tracks_mvt_layer"

function fakeMap(initialLayerIds) {
  const layers = initialLayerIds.map((id) => ({ id }))
  const sources = {}
  const indexOf = (id) => layers.findIndex((layer) => layer.id === id)
  const insert = (layer, beforeId) => {
    const at = beforeId ? indexOf(beforeId) : -1
    if (at === -1) layers.push(layer)
    else layers.splice(at, 0, layer)
  }
  return {
    order: () => layers.map((layer) => layer.id),
    getStyle: () => ({ layers: layers.map((layer) => ({ id: layer.id })) }),
    getLayer: (id) => layers.find((layer) => layer.id === id),
    addLayer: (config, beforeId) =>
      insert({ ...config, paint: { ...config.paint } }, beforeId),
    moveLayer: (id, beforeId) => {
      const [layer] = layers.splice(indexOf(id), 1)
      insert(layer, beforeId)
    },
    removeLayer: (id) => layers.splice(indexOf(id), 1),
    getSource: (id) => sources[id],
    addSource: (id, spec) => {
      sources[id] = {
        ...spec,
        setData(data) {
          this.data = data
        },
      }
    },
    removeSource: (id) => delete sources[id],
    setPaintProperty: (id, property, value) => {
      const layer = layers.find((candidate) => candidate.id === id)
      if (layer) layer.paint[property] = value
    },
    setLayoutProperty: (id, property, value) => {
      const layer = layers.find((candidate) => candidate.id === id)
      if (layer) layer[property] = value
    },
    setFilter: () => {},
    on: () => {},
    off: () => {},
    getZoom: () => 15,
    getCenter: () => ({ lng: 12.39, lat: 51.32 }),
    getCanvas: () => ({ style: {} }),
  }
}

function installAnimationStubs(t) {
  let requested = 0
  const original = {
    raf: globalThis.requestAnimationFrame,
    caf: globalThis.cancelAnimationFrame,
  }
  globalThis.requestAnimationFrame = () => ++requested
  globalThis.cancelAnimationFrame = () => {}
  t.after(() => {
    globalThis.requestAnimationFrame = original.raf
    globalThis.cancelAnimationFrame = original.caf
  })
  return () => requested
}

const track = {
  type: "Feature",
  geometry: {
    type: "LineString",
    coordinates: [
      [12.37, 51.33],
      [12.38, 51.33],
      [12.38, 51.34],
      [12.39, 51.34],
    ],
  },
  properties: { id: 39, color: "#6366F1" },
}

function mountAfterBaseTracks(t) {
  const animationRequests = installAnimationStubs(t)
  const map = fakeMap(["basemap"])
  const tracksLayer = new TracksLayer(map)
  tracksLayer.add({ type: "FeatureCollection", features: [] })
  map.addLayer({ id: "tracks-mvt" })
  map.addLayer({ id: "points-mvt" })
  return { map, tracksLayer, animationRequests }
}

test("the selection border sits above the base tile tracks once a track is selected", (t) => {
  const { map, tracksLayer } = mountAfterBaseTracks(t)

  tracksLayer.setSelectedTrack(track)

  const order = map.order()
  assert.ok(
    order.indexOf("tracks-selection-border") > order.indexOf("tracks-mvt"),
    `selection border must cover tracks-mvt, got ${order.join(" < ")}`,
  )
  assert.ok(
    order.indexOf("tracks-selection-flow") >
      order.indexOf("tracks-selection-border"),
  )
  assert.ok(
    order.indexOf("tracks-selection-flow") > order.indexOf("tracks-mvt"),
  )
})

test("segment highlighting keeps the whole selection above the base tile tracks", (t) => {
  const { map, tracksLayer } = mountAfterBaseTracks(t)

  tracksLayer.setSelectedTrack(track)
  tracksLayer.showSegments(track, [
    {
      mode: "walking",
      color: "#22C55E",
      coordinates: track.geometry.coordinates.slice(0, 2),
    },
    {
      mode: "walking",
      color: "#22C55E",
      coordinates: track.geometry.coordinates.slice(2),
    },
  ])

  const order = map.order()
  const base = order.indexOf("tracks-mvt")
  for (const id of [
    "tracks-selection-border",
    "tracks-segments",
    "tracks-selection-flow",
  ]) {
    assert.ok(
      order.indexOf(id) > base,
      `${id} must be above tracks-mvt, got ${order.join(" < ")}`,
    )
  }
})

test("selecting a track works when no tile tracks layer exists", (t) => {
  installAnimationStubs(t)
  const map = fakeMap(["basemap"])
  const tracksLayer = new TracksLayer(map)
  tracksLayer.add({ type: "FeatureCollection", features: [] })

  assert.doesNotThrow(() => tracksLayer.setSelectedTrack(track))
})

const walkingSegments = [
  {
    mode: "walking",
    color: "#22C55E",
    coordinates: track.geometry.coordinates.slice(0, 2),
  },
  {
    mode: "walking",
    color: "#22C55E",
    coordinates: track.geometry.coordinates.slice(2),
  },
]

test("reselecting without keeping segments hides them, so the opaque flow base never alternates with segment colours", (t) => {
  const { map, tracksLayer } = mountAfterBaseTracks(t)
  tracksLayer.setSelectedTrack(track)
  tracksLayer.showSegments(track, walkingSegments)

  tracksLayer.setSelectedTrack({ ...track, properties: { id: 40 } })

  assert.equal(tracksLayer.segmentsActive, false)
  assert.equal(map.getLayer("tracks-segments").visibility, "none")
})

test("reselecting while keeping segments leaves them visible", (t) => {
  const { map, tracksLayer } = mountAfterBaseTracks(t)
  tracksLayer.setSelectedTrack(track)
  tracksLayer.showSegments(track, walkingSegments)

  tracksLayer.setSelectedTrack(track, { preserveSegments: true })

  assert.equal(tracksLayer.segmentsActive, true)
  assert.notEqual(map.getLayer("tracks-segments").visibility, "none")
})

test("segment highlighting renders for a map-matched track whose display geometry is a MultiLineString", (t) => {
  const { map, tracksLayer } = mountAfterBaseTracks(t)
  const matchedTrack = {
    ...track,
    geometry: {
      type: "MultiLineString",
      coordinates: [track.geometry.coordinates],
    },
  }
  tracksLayer.setSelectedTrack(matchedTrack)

  tracksLayer.showSegments(matchedTrack, walkingSegments)

  assert.equal(tracksLayer.segmentsActive, true)
  assert.equal(map.getSource("tracks-segments-source").data.features.length, 2)
})

const originalGeometry = {
  type: "LineString",
  coordinates: [
    [12.37, 51.331],
    [12.39, 51.341],
  ],
}

test("compare mode keeps the recorded dashes above the static matched route", (t) => {
  const { map, tracksLayer, animationRequests } = mountAfterBaseTracks(t)

  tracksLayer.setSelectedTrack(track, { compareGeometry: originalGeometry })

  const order = map.order()
  const original = order.indexOf("tracks-compare-original")
  assert.ok(original > order.indexOf("tracks-mvt"), order.join(" < "))
  assert.ok(
    original > order.indexOf("tracks-selection-flow"),
    order.join(" < "),
  )
  assert.equal(animationRequests(), 0)
  assert.deepEqual(
    map.getSource("tracks-compare-original-source").data.features[0].geometry,
    originalGeometry,
  )
})

test("accepted matches use a thin solid route without requesting animation frames", (t) => {
  const { map, tracksLayer, animationRequests } = mountAfterBaseTracks(t)
  tracksLayer.setSelectedTrack({
    ...track,
    properties: { ...track.properties, map_matching_available: true },
  })

  assert.equal(animationRequests(), 0)
  assert.equal(map.getLayer("tracks-selection-flow").paint["line-width"], 3)
  const gradient = map.getLayer("tracks-selection-flow").paint["line-gradient"]
  assert.equal(gradient[4], "#6366F1")
  assert.equal(gradient[6], "#6366F1")
  assert.equal(map.getLayer("tracks-selection-border").paint["line-width"], 5)
})

test("ordinary track selection restores its animation after inspecting a match", (t) => {
  const { map, tracksLayer, animationRequests } = mountAfterBaseTracks(t)
  tracksLayer.setSelectedTrack({
    ...track,
    properties: { ...track.properties, map_matching_available: true },
  })
  tracksLayer.setSelectedTrack(track)

  assert.equal(animationRequests(), 1)
  assert.equal(map.getLayer("tracks-selection-flow").paint["line-width"], 6)
  assert.equal(map.getLayer("tracks-selection-border").paint["line-width"], 10)
})

test("segment highlighting cannot cover the recorded comparison line", (t) => {
  const { map, tracksLayer } = mountAfterBaseTracks(t)
  tracksLayer.setSelectedTrack(track, { compareGeometry: originalGeometry })
  tracksLayer.showSegments(track, walkingSegments)

  const order = map.order()
  assert.ok(
    order.indexOf("tracks-compare-original") >
      order.indexOf("tracks-selection-flow"),
  )
  assert.ok(
    order.indexOf("tracks-compare-original") > order.indexOf("tracks-segments"),
  )
})

test("selecting without compare geometry clears the original underlay", (t) => {
  const { map, tracksLayer } = mountAfterBaseTracks(t)
  tracksLayer.setSelectedTrack(track, { compareGeometry: originalGeometry })

  tracksLayer.setSelectedTrack({ ...track, properties: { id: 40 } })

  assert.deepEqual(
    map.getSource("tracks-compare-original-source").data.features,
    [],
  )
})

test("clearing the selection clears the original underlay", (t) => {
  const { map, tracksLayer } = mountAfterBaseTracks(t)
  tracksLayer.setSelectedTrack(track, { compareGeometry: originalGeometry })

  tracksLayer.setSelectedTrack(null)

  assert.deepEqual(
    map.getSource("tracks-compare-original-source").data.features,
    [],
  )
})

test("comparison lines use the same antimeridian wrapping as the selected route", (t) => {
  const { map, tracksLayer } = mountAfterBaseTracks(t)
  const geometry = {
    type: "LineString",
    coordinates: [
      [179, 50],
      [179.5, 51],
      [-179.5, 52],
      [-179, 53],
    ],
  }
  tracksLayer.setSelectedTrack(
    { ...track, geometry },
    { compareGeometry: geometry },
  )
  const route = (id) => map.getSource(id).data.features[0].geometry.coordinates
  assert.deepEqual(
    route("tracks-compare-original-source"),
    route("tracks-selection-source"),
  )
  assert.equal(route("tracks-compare-original-source").at(-1)[0], 181)
})

test("the selected route replaces only its own tile and preserves flight filters", (t) => {
  installAnimationStubs(t)
  const map = fakeMap(["tracks-mvt"])
  const tiles = new TracksMvtLayer(map)
  const selection = new TracksLayer(map, {
    onRouteSelection: (id) => tiles.setSelectedTrackId(id),
  })
  selection.add({ type: "FeatureCollection", features: [] })
  let filter
  map.setFilter = (id, value) => {
    if (id === "tracks-mvt") filter = value
  }
  tiles.setFlightWindows([[1, 2]])
  const flights = filter
  const select = (id) =>
    selection.setSelectedTrack({
      ...track,
      properties: { id, map_matching_available: true },
    })
  select(39)
  assert.deepEqual(filter, [
    "!",
    ["any", flights[1][1], ["==", ["get", "id"], 39]],
  ])
  select("43")
  tiles.setFlightWindows([])
  assert.deepEqual(filter, ["!", ["any", ["==", ["get", "id"], 43]]])
  selection.setSelectedTrack(null)
  assert.equal(filter, null)
  select(43)
  selection.remove()
  assert.equal(filter, null)
})

test("closing the point editor cannot restore an obsolete selection exclusion", () => {
  const map = fakeMap(["tracks-mvt", "tracks-mvt-polar"])
  const filters = new Map()
  map.getFilter = (id) => filters.get(id)
  map.setFilter = (id, value) => filters.set(id, value)
  const tiles = new TracksMvtLayer(map)
  const editor = new TileExclusions(map)
  tiles.setSelectedTrackId(39)
  editor.apply({ trackId: 39, pointIds: [] })
  tiles.setSelectedTrackId(null)
  editor.restore()
  assert.equal(filters.get("tracks-mvt"), null)
  assert.equal(filters.get("tracks-mvt-polar"), null)
})

test("speed coloring keeps the recorded tiles visible across selection and toggles", (t) => {
  installAnimationStubs(t)
  const map = fakeMap(["tracks-mvt"])
  let excluded
  const layer = new TracksLayer(map, {
    onRouteSelection: (id) => {
      excluded = id
    },
  })
  layer.add({ type: "FeatureCollection", features: [] })
  const feature = {
    ...track,
    properties: { id: 39, map_matching_available: true },
  }
  const counts = () =>
    [layer.selectionSourceId, layer.compareSourceId].map(
      (id) => map.getSource(id).data.features.length,
    )
  layer.setSelectedTrack(feature, { compareGeometry: track.geometry })
  layer.showSegments(feature, walkingSegments)
  layer.setSpeedColoring(true)
  assert.equal(map.getLayer("tracks-segments").visibility, "none")
  assert.equal(excluded, null)
  assert.deepEqual(counts(), [0, 0])
  layer.setSpeedColoring(false)
  assert.equal(map.getLayer("tracks-segments").visibility, "visible")
  assert.deepEqual(counts(), [1, 1])
  assert.equal(excluded, 39)
  layer.setSpeedColoring(true)
  layer.setSelectedTrack(feature)
  layer.showSegments(feature, walkingSegments)
  assert.equal(map.getLayer("tracks-segments").visibility, "none")
  assert.deepEqual(counts(), [0, 0])
  assert.equal(excluded, null)
})
