import assert from "node:assert/strict"
import test from "node:test"
import StatPage from "controllers/stat_page_controller"

function page() {
  const button = {
    classList: { add() {}, remove() {}, toggle() {} },
    setAttribute() {},
  }
  const controller = new StatPage()
  const layers = []
  const map = {
    addSource(_, s) {
      this.source = s
    },
    fitBounds(b) {
      this.bounds = b
    },
    on() {},
    addLayer(l) {
      layers.push(l)
    },
    getLayer() {
      return true
    },
    setLayoutProperty() {},
    remove() {},
  }
  Object.assign(controller, {
    month: 2,
    year: 2024,
    map,
    element: {
      dataset: { cacheScope: "user-scope", privacyFingerprint: "mask-v2" },
    },
    heatmapBtnTarget: button,
    pointsBtnTarget: button,
    request: new AbortController(),
  })
  return { controller, map, layers }
}

test("monthly density uses a masked, account-specific vector source and preserves zero axes", async (t) => {
  const { controller, map, layers } = page()
  const request = t.mock.method(globalThis, "fetch", async () => ({
    ok: true,
    json: async () => ({ min_lng: 0, min_lat: 0, max_lng: 11, max_lat: 12 }),
  }))
  await controller.loadMonthData(controller.request.signal)
  assert.equal(request.mock.callCount(), 1)
  const bounds = new URL(
    request.mock.calls[0].arguments[0],
    "https://example.test",
  )
  assert.equal(bounds.pathname, "/api/v1/maps/hexagons/bounds")
  assert.equal(bounds.searchParams.get("mask_privacy_zones"), "true")
  assert.equal(map.source.type, "vector")
  const [tile] = map.source.tiles
  assert.ok(tile.startsWith("/api/v1/tiles/points/{z}/{x}/{y}.mvt?"))
  const params = new URLSearchParams(tile.split("?")[1])
  assert.equal(params.get("mask_privacy_zones"), "true")
  assert.equal(params.get("u"), "user-scope")
  assert.equal(params.get("pz"), "mask-v2")
  assert.equal(params.get("end_at"), "2024-02-29T23:59:59")
  assert.deepEqual(map.bounds, [
    [0, 0],
    [11, 12],
  ])
  assert.deepEqual(
    layers.map((l) => l["source-layer"]),
    ["points", "points"],
  )
})

test("leaving aborts bounds and prevents late map updates", async (t) => {
  const { controller, map } = page()
  t.mock.method(globalThis, "fetch", async (_url, { signal }) => {
    controller.disconnect()
    assert.equal(signal.aborted, true)
    return { ok: true }
  })
  await controller.loadMonthData(controller.request.signal)
  assert.equal(map.source, undefined)
})
