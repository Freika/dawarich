import assert from "node:assert/strict"
import test from "node:test"
import { HexagonLayer } from "maps_maplibre/layers/hexagon_layer"

function fixture() {
  const sources = new Map(),
    layers = new Map(),
    listeners = new Map(),
    states = []
  const canvas = { style: {} }
  const map = {
    addSource: (id, source) => sources.set(id, source),
    getSource: (id) => sources.get(id),
    removeSource: (id) => sources.delete(id),
    addLayer: (config) => layers.set(config.id, config),
    getLayer: (id) => layers.get(id),
    removeLayer: (id) => layers.delete(id),
    setLayoutProperty(id, key, value) {
      layers.get(id)[key] = value
    },
    getCanvas: () => canvas,
    setFeatureState: (key, state) => states.push([key, state]),
    on(event, ...args) {
      assert.ok(!listeners.has(event))
      listeners.set(event, args.at(-1))
    },
    off(event, ...args) {
      assert.equal(listeners.get(event), args.at(-1))
      listeners.delete(event)
    },
  }
  let html,
    errors = 0
  const layer = new HexagonLayer(map, {
    startAt: "2026-01-01",
    endAt: "2026-01-31",
    cacheScope: "user-a",
    importId: 42,
    onTileError: () => errors++,
  })
  layer.popup = {
    setLngLat() {
      return this
    },
    setHTML(text) {
      html = text
      return this
    },
    addTo() {},
    remove() {
      html = null
    },
  }
  layer.add()
  const hover = (id) =>
    listeners.get("mousemove")({
      features: [{ id, properties: { count: 2501 } }],
      lngLat: [0, 0],
    })
  return {
    layer,
    hover,
    sources,
    layers,
    states,
    listeners,
    canvas,
    html: () => html,
    errors: () => errors,
  }
}

test("vector tiles carry the account, import, period and a lossless H3 id", () => {
  const { layer, sources, layers, listeners } = fixture()
  const source = sources.get(layer.sourceId)
  assert.equal(source.type, "vector")
  assert.equal(source.promoteId.hexagons, "h3_index")
  assert.equal(
    source.tiles[0],
    "/api/v1/tiles/hexagons/{z}/{x}/{y}.mvt?start_at=2026-01-01&end_at=2026-01-31&import_id=42&u=user-a",
  )
  assert.equal(layers.size, 2)
  for (const config of layers.values())
    assert.equal(config["source-layer"], "hexagons")
  layer.update({ startAt: "2026-02-01", endAt: "2026-02-28" })
  assert.match(sources.get(layer.sourceId).tiles[0], /start_at=2026-02-01/)
  layer.remove()
  assert.equal(listeners.size, 0)
  assert.equal(sources.size, 0)
})

test("hover highlights all fragments and shows the cell count until leave, hide or zoom", () => {
  globalThis.document = {
    getElementById: () => ({
      textContent: JSON.stringify({ hexagons: { points: "%{count} points" } }),
    }),
  }
  const { layer, hover, states, canvas, html, listeners } = fixture()
  const id = "86754e64fffffff"
  hover(id)
  hover(id)
  assert.equal(states.length, 1)
  assert.deepEqual(states[0], [
    { source: layer.sourceId, sourceLayer: "hexagons", id },
    { hover: true },
  ])
  assert.equal(html(), `${(2501).toLocaleString()} points`)
  assert.equal(canvas.style.cursor, "pointer")
  hover("86754e65fffffff")
  assert.deepEqual(states[1][1], { hover: false })
  listeners.get("mouseleave")()
  assert.equal(html(), null)
  hover(id)
  listeners.get("zoomstart")()
  assert.equal(canvas.style.cursor, "")
  hover(id)
  layer.hide()
  assert.equal(html(), null)
  assert.equal(layer.hoveredId, null)
  layer.show()
  hover(id)
  layer.update({ startAt: "2026-03-01", endAt: "2026-03-31" })
  assert.equal(html(), null)
  layer.remove()
  delete globalThis.document
})

test("reports a failed tile once and ignores aborted loads", () => {
  const { layer, listeners, errors } = fixture()
  const onError = listeners.get("error")
  onError({ sourceId: layer.sourceId, error: { name: "AbortError" } })
  assert.equal(errors(), 0)
  onError({ sourceId: layer.sourceId, error: new Error("offline") })
  onError({ sourceId: layer.sourceId, error: new Error("offline") })
  assert.equal(errors(), 1)
  let refreshed
  layer.map.refreshTiles = (id) => {
    refreshed = id
  }
  layer.retry()
  assert.equal(refreshed, layer.sourceId)
  onError({ sourceId: layer.sourceId, error: new Error("still offline") })
  assert.equal(errors(), 2)
  layer.remove()
})
