import assert from "node:assert/strict"
import test from "node:test"
import { expression } from "@maplibre/maplibre-gl-style-spec"
import { TracksMvtLayer } from "maps_maplibre/layers/tracks_mvt_layer"
import { withTileVersion } from "maps_maplibre/utils/tile_freshness"

function fakeMap() {
  const layers = []
  const sources = new Set()
  const paintCalls = []
  const filterCalls = []
  const listeners = new Map()
  return {
    layers,
    paintCalls,
    filterCalls,
    sourceFeatures: [],
    querySourceFeatures() {
      return this.sourceFeatures
    },
    addSource(id) {
      sources.add(id)
    },
    removeSource(id) {
      sources.delete(id)
    },
    getSource(id) {
      return sources.has(id) ? {} : undefined
    },
    addLayer(config, before) {
      const index = before ? layers.indexOf(before) : -1
      if (index >= 0) layers.splice(index, 0, config.id)
      else layers.push(config.id)
    },
    removeLayer(id) {
      const index = layers.indexOf(id)
      if (index >= 0) layers.splice(index, 1)
    },
    getLayer(id) {
      return layers.includes(id) ? { id } : undefined
    },
    getStyle() {
      return { layers: layers.map((id) => ({ id })) }
    },
    setLayoutProperty() {},
    setPaintProperty(layerId, property, value) {
      paintCalls.push({ layerId, property, value })
    },
    setFilter(layerId, filter) {
      filterCalls.push({ layerId, filter })
    },
    on(event, callback) {
      listeners.set(event, callback)
    },
    off(event, callback) {
      if (listeners.get(event) === callback) listeners.delete(event)
    },
    listenerCount(event) {
      return listeners.has(event) ? 1 : 0
    },
    emit(event, data) {
      listeners.get(event)?.(data)
    },
  }
}

function build(options = {}) {
  const map = fakeMap()
  const layer = new TracksMvtLayer(map, {
    cacheScope: "scope-1",
    startAt: "2024-01-01T00:00",
    endAt: "2024-12-31T23:59",
    tracksEnabled: true,
    ...options,
  })
  layer.add({})
  return { map, layer }
}

test("speed coloring requests segment speeds and interpolates the saved scale", () => {
  const { layer } = build({
    speedColoring: true,
    speedColorScale: "80:#ff0000|0:#00ff00|40:#0000ff|40:#0000ff",
  })
  assert.match(layer._buildTileUrl(), /speed_coloring=true/)
  const color = layer.getLayerConfigs()[0].paint["line-color"]
  const compiled = expression.createExpression(
    color,
    "layers[0].paint.line-color",
  )
  assert.equal(compiled.result, "success")
  const evaluate = (properties) =>
    compiled.value.evaluate({ zoom: 15 }, { properties })
  assert.notDeepEqual(
    evaluate({ segment_speed: 0 }),
    evaluate({ segment_speed: 80 }),
  )
  assert.deepEqual(
    evaluate({ avg_speed: 40 }),
    evaluate({ segment_speed: 40, avg_speed: 0 }),
  )
})

test("invalid or single-stop speed scales fall back to usable default colors", () => {
  const { layer: defaults } = build({ speedColoring: true })
  for (const speedColorScale of [
    "viridis",
    "0:red|40:#fff000",
    "0:#00ff00",
    "0:#00ff00|0:#ff0000",
    "NaN:#00ff00|40:#ff0000",
  ]) {
    const { layer } = build({ speedColoring: true, speedColorScale })
    assert.deepEqual(layer._lineColor(), defaults._lineColor())
  }
})

test("speed mode changes preserve visibility, order, scope and flight filters", () => {
  const { map, layer } = build({ importId: "42", tracksEnabled: false })
  map.addLayer({ id: "points-above" })
  layer.setFlightWindows([[100, 200]])
  layer.setSpeedColoring({ enabled: true, scale: "0:#00ff00|80:#ff0000" })
  assert.equal(layer.visible, false)
  assert.deepEqual(map.layers, ["tracks-mvt", "points-above"])
  assert.match(layer._tileUrl, /import_id=42/)
  assert.match(layer._tileUrl, /start_at=/)
  assert.match(layer._tileUrl, /speed_coloring=true/)
  assert.equal(map.filterCalls.length, 2)
  const originalUrl = layer._tileUrl
  layer.setSpeedColoring({ enabled: true, scale: "0:#ffffff|80:#000000" })
  assert.equal(layer._tileUrl, originalUrl)
  assert.deepEqual(map.paintCalls.at(-1).value, layer._lineColor())
  layer.setSpeedColoring({ enabled: false })
  assert.ok(!layer._tileUrl.includes("speed_coloring"))
  assert.equal(layer._lineColor(), "#6366F1")
})

test("track tile URLs carry the per-user cache scope", () => {
  const { layer } = build()
  const tileUrl = layer._buildTileUrl()
  assert.match(tileUrl, /^\/api\/v1\/tiles\/tracks\/\{z\}\/\{x\}\/\{y\}\.mvt\?/)
  assert.equal(new URLSearchParams(tileUrl.split("?")[1]).get("u"), "scope-1")
})

test("track tile URLs preserve the selected import scope", () => {
  const { layer } = build({ importId: "42" })
  const params = new URLSearchParams(layer._buildTileUrl().split("?")[1])

  assert.equal(params.get("import_id"), "42")
})

test("visibility is controlled only by the canonical Tracks setting", () => {
  const { layer } = build({ tracksEnabled: false, routesVisible: true })
  assert.equal(layer.visible, false)
  layer.setEnabled(true)
  assert.equal(layer.visible, true)
})

test("track color repaints the MVT line", () => {
  const { map, layer } = build()
  layer.setColors({ trackColor: "#abcdef", routeColor: "#123456" })
  assert.equal(
    map.paintCalls.findLast((call) => call.property === "line-color").value,
    "#abcdef",
  )
})

test("flight windows become a tile filter using track timestamps", () => {
  const { map, layer } = build()
  layer.setFlightWindows([[100, 200]])
  assert.match(JSON.stringify(map.filterCalls.at(-1).filter), /start_timestamp/)
  assert.match(JSON.stringify(map.filterCalls.at(-1).filter), /end_timestamp/)
})

test("refresh without in-place reloading preserves layer order", () => {
  const { map, layer } = build()
  map.addLayer({ id: "points-above" })
  layer.refresh()
  assert.deepEqual(map.layers, ["tracks-mvt", "points-above"])
})

test("map-level error listener is removed with the layer", () => {
  const { map, layer } = build({ onTileError() {} })
  assert.equal(map.listenerCount("error"), 1)
  layer.remove()
  assert.equal(map.listenerCount("error"), 0)
})

test("reports empty loaded Track tiles once and removes the listener on teardown", () => {
  let reported = 0
  const { map, layer } = build({
    onEmptyTracks: () => {
      reported += 1
    },
  })
  assert.equal(map.listenerCount("sourcedata"), 1)
  map.emit("sourcedata", { sourceId: "points-mvt", isSourceLoaded: true })
  map.emit("sourcedata", { sourceId: layer.sourceId, isSourceLoaded: false })
  assert.equal(reported, 0)
  map.emit("sourcedata", { sourceId: layer.sourceId, isSourceLoaded: true })
  map.emit("sourcedata", { sourceId: layer.sourceId, isSourceLoaded: true })
  assert.equal(reported, 1)
  layer.remove()
  assert.equal(map.listenerCount("sourcedata"), 0)
})

test("does not report an empty tile after Track features have loaded", () => {
  let reported = 0
  const { map, layer } = build({
    onEmptyTracks: () => {
      reported += 1
    },
  })
  map.sourceFeatures = [{ id: 1 }]
  map.emit("sourcedata", { sourceId: layer.sourceId, isSourceLoaded: true })
  assert.equal(reported, 0)
  assert.equal(map.listenerCount("sourcedata"), 0)
})

test("refresh reloads tiles in place with a fresh version, so rendered tracks stay on screen", () => {
  const { map, layer } = build()
  const reloads = []
  map.refreshTiles = (sourceId) => reloads.push(sourceId)
  map.removeLayer = () => assert.fail("refresh must not remove the layer")
  map.removeSource = () => assert.fail("refresh must not remove the source")
  const tile = () =>
    withTileVersion(
      new URL("/api/v1/tiles/tracks/1/2/3.mvt", "http://x.test"),
    ).searchParams.get("_")
  const before = tile()

  layer.refresh()

  assert.deepEqual(reloads, ["tracks-mvt-source"])
  assert.notEqual(tile(), before)
})

test("a request cancelled by a newer refresh is not a tile failure", () => {
  const reported = []
  const { map } = build({ onTileError: () => reported.push("failed") })

  map.emit("error", {
    sourceId: "tracks-mvt-source",
    error: new Error("AbortError"),
  })
  assert.deepEqual(reported, [])

  map.emit("error", { sourceId: "tracks-mvt-source", error: new Error("500") })
  assert.deepEqual(reported, ["failed"])
})

test("waits for polar tiles before reporting empty tracks", () => {
  let reports = 0
  const { map, layer } = build({ onEmptyTracks: () => reports++ })
  map.getProjection = () => ({ type: "globe" })
  map.getBounds = () => ({ getNorth: () => 90, getSouth: () => 70 })
  map.emit("moveend")
  map.isSourceLoaded = (id) => id === layer.sourceId
  map.emit("sourcedata", { sourceId: layer.sourceId, isSourceLoaded: true })
  assert.equal(reports, 0)
  map.isSourceLoaded = () => true
  map.querySourceFeatures = (id) => (id === layer.polarId ? [{ id: 1 }] : [])
  map.emit("sourcedata", { sourceId: layer.polarId, isSourceLoaded: true })
  assert.equal(reports, 0)
  assert.equal(map.listenerCount("sourcedata"), 0)
})

test("polar track tiles follow the globe viewport, filters and account window", () => {
  const { map, layer } = build({ importId: "42" })
  const polar = "tracks-mvt-polar"
  const configs = new Map()
  const add = map.addSource.bind(map)
  map.addSource = (id, config) => {
    configs.set(id, config)
    add(id, config)
  }
  let north = 70
  let south = 60
  map.getProjection = () => ({ type: "globe" })
  map.getBounds = () => ({ getNorth: () => north, getSouth: () => south })
  map.emit("moveend")
  assert.equal(configs.size, 0)
  const opacity = ["case", ["==", ["get", "id"], 7], 1, 0.2]
  map.getPaintProperty = (id, property) => {
    assert.equal(id, layer.id)
    assert.equal(property, "line-opacity")
    return opacity
  }
  const addLayer = map.addLayer.bind(map)
  map.addLayer = (config, before) => {
    assert.deepEqual(config.paint["line-opacity"], opacity)
    addLayer(config, before)
  }
  north = 90
  map.emit("moveend")
  const source = configs.get(polar)
  assert.equal(source.maxzoom, 0)
  const params = new URLSearchParams(source.tiles[0].split("?")[1])
  assert.equal(params.get("polar"), "true")
  assert.equal(params.get("u"), "scope-1")
  assert.equal(params.get("import_id"), "42")
  assert.equal(params.get("start_at"), layer.startAt)
  assert.equal(params.get("end_at"), layer.endAt)
  assert.deepEqual(map.layers, [polar, "tracks-mvt"])
  layer.setFlightWindows([[100, 200]])
  assert.equal(map.filterCalls.at(-1).layerId, polar)
  layer.setColors({ trackColor: "#badbad" })
  assert.equal(map.paintCalls.at(-1).value, "#badbad")
  map.getProjection = () => ({ type: "mercator" })
  map.emit("projectiontransition")
  assert.equal(map.getSource(polar), undefined)
  north = -70
  south = -90
  map.getProjection = () => ({ type: "globe" })
  map.emit("projectiontransition")
  assert.ok(map.getLayer(polar))
  layer.setEnabled(false)
  assert.equal(map.getSource(polar), undefined)
  layer.setEnabled(true)
  assert.ok(map.getLayer(polar))
  layer.remove()
  assert.equal(map.getSource(polar), undefined)
  assert.equal(map.listenerCount("moveend"), 0)
  assert.equal(map.listenerCount("projectiontransition"), 0)
})
