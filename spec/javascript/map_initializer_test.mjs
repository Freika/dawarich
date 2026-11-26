import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"

const basemapUrlSource = await readFile(
  new URL(
    "../../app/javascript/maps_maplibre/utils/basemap_url.js",
    import.meta.url,
  ),
  "utf8",
)

const tileFreshnessSource = await readFile(
  new URL(
    "../../app/javascript/maps_maplibre/utils/tile_freshness.js",
    import.meta.url,
  ),
  "utf8",
)

const globeProjectionSource = await readFile(
  new URL(
    "../../app/javascript/maps_maplibre/utils/globe_projection.js",
    import.meta.url,
  ),
  "utf8",
)

// Date.now() collides when two loads land in the same millisecond, and the
// cached module keeps the previous test's fakes.
let moduleLoadCount = 0

async function loadMapInitializer({ getMapStyle, Toast }) {
  const source = await readFile(
    new URL(
      "../../app/javascript/controllers/maps/maplibre/map_initializer.js",
      import.meta.url,
    ),
    "utf8",
  )
  const withoutImports = source.replace(/^import[\s\S]*?from "[^"]+";?\n/gm, "")
  const dependencies = `
    const maplibregl = globalThis.__mapInitializerMaplibre
    const getMapStyle = globalThis.__mapInitializerGetMapStyle
    const Toast = globalThis.__mapInitializerToast
    const translate = (key) => key
    const startMapLoading = () => {}
    const finishMapLoadingOn = () => {}
    const collapsedAttributionControl = () => new maplibregl.AttributionControl()
    ${basemapUrlSource.replace(/^export /gm, "")}
    ${tileFreshnessSource}
    ${globeProjectionSource.replace(/^export /gm, "")}
  `
  globalThis.__mapInitializerGetMapStyle = getMapStyle
  globalThis.__mapInitializerToast = Toast
  const url = `data:text/javascript;base64,${Buffer.from(`${dependencies}\n${withoutImports}`).toString("base64")}`
  moduleLoadCount += 1
  return await import(`${url}#${moduleLoadCount}`)
}

class FakeMap {
  constructor(options) {
    this.options = options
    this.listeners = { "style.load": [], error: [], load: [] }
    this.setStyles = []
  }

  on(event, callback) {
    this.listeners[event].push(callback)
  }

  once(event, callback) {
    const wrapped = (payload) => {
      this.off(event, wrapped)
      callback(payload)
    }
    this.on(event, wrapped)
  }

  off(event, callback) {
    this.listeners[event] = this.listeners[event].filter((c) => c !== callback)
  }

  emit(event, payload) {
    for (const callback of [...this.listeners[event]]) callback(payload)
  }

  setStyle(style, options) {
    this.setStyles.push({ style, options })
  }

  addControl() {}
}

const STYLE_URL = "https://tiles.example/style.json"

async function initializeWithCustomStyle({ emitOnConstruct } = {}) {
  const state = { map: null, errors: [] }
  globalThis.__mapInitializerMaplibre = {
    Map: class extends FakeMap {
      constructor(options) {
        super(options)
        state.map = this
        if (emitOnConstruct) queueMicrotask(() => emitOnConstruct(this))
      }
    },
    NavigationControl: class {},
    AttributionControl: class {},
  }
  state.fallback = { version: 8, sources: {}, layers: [] }
  const { MapInitializer } = await loadMapInitializer({
    getMapStyle: async (_styleName, options) =>
      options.vectorTilesUrl ? STYLE_URL : state.fallback,
    Toast: { error: (message) => state.errors.push(message) },
  })

  await MapInitializer.initialize({}, { vectorTilesUrl: STYLE_URL })
  await new Promise((resolve) => setImmediate(resolve))
  return state
}

async function tileTransformRequest() {
  const state = { map: null }
  globalThis.__mapInitializerMaplibre = {
    Map: class extends FakeMap {
      constructor(options) {
        super(options)
        state.map = this
      }
    },
    NavigationControl: class {},
    AttributionControl: class {},
  }
  const { MapInitializer } = await loadMapInitializer({
    getMapStyle: async () => ({ version: 8, sources: {}, layers: [] }),
    Toast: { error: () => {} },
  })

  globalThis.window = { location: { origin: "https://app.example" } }
  await MapInitializer.initialize({}, {})

  return state.map.options.transformRequest
}

async function loadedInitializer() {
  const state = { map: null }
  globalThis.__mapInitializerMaplibre = {
    Map: class extends FakeMap {
      constructor(options) {
        super(options)
        state.map = this
      }
    },
    NavigationControl: class {},
    AttributionControl: class {},
  }
  const module = await loadMapInitializer({
    getMapStyle: async () => ({ version: 8, sources: {}, layers: [] }),
    Toast: { error: () => {} },
  })
  globalThis.window = { location: { origin: "https://app.example" } }
  await module.MapInitializer.initialize({}, {})
  return { ...module, transformRequest: state.map.options.transformRequest }
}

test("same-origin tile requests ride on the session cookie, with no key", async (t) => {
  t.after(() => {
    delete globalThis.window
  })
  const transformRequest = await tileTransformRequest()

  const result = transformRequest("/api/v1/tiles/points/1/2/3.mvt")

  assert.equal(result.credentials, "same-origin")
  assert.equal(result.headers, undefined)
})

test("never sends credentials to another origin", async (t) => {
  t.after(() => {
    delete globalThis.window
  })
  const transformRequest = await tileTransformRequest()

  // Every shape a hostile custom basemap or third-party style could produce
  const foreign = [
    "https://evil.example/api/v1/tiles/points/1/2/3.mvt",
    "//evil.example/api/v1/tiles/points/1/2/3.mvt",
    "https://app.example@evil.example/api/v1/tiles/points/1/2/3.mvt",
    "https://app.example.evil.example/api/v1/tiles/points/1/2/3.mvt",
    "http://app.example/api/v1/tiles/points/1/2/3.mvt",
    "https://app.example:8443/api/v1/tiles/points/1/2/3.mvt",
  ]

  for (const url of foreign) {
    const result = transformRequest(url)
    assert.equal(result.headers, undefined, `headers sent to ${url}`)
    assert.equal(result.credentials, undefined, `credentials sent to ${url}`)
  }
})

test("leaves a pmtiles request for another host as MapLibre wrote it", async (t) => {
  t.after(() => {
    delete globalThis.window
  })
  const transformRequest = await tileTransformRequest()
  const url = "pmtiles://https://tiles.example/planet.pmtiles/3/1/2"

  assert.deepEqual(transformRequest(url), { url })
})

test("falls back from an unavailable initial custom style URL", async () => {
  const state = await initializeWithCustomStyle({
    emitOnConstruct: (map) =>
      map.emit("error", { error: { url: STYLE_URL, status: 404 } }),
  })

  assert.deepEqual(state.map.setStyles, [
    { style: state.fallback, options: { diff: false } },
  ])
  assert.equal(state.errors.length, 1)
})

test("keeps a custom style whose tiles fail to load", async () => {
  const state = await initializeWithCustomStyle({
    emitOnConstruct: (map) =>
      map.emit("error", { error: { url: "https://tiles.example/3/4/5.pbf" } }),
  })

  assert.deepEqual(state.map.setStyles, [])
  assert.deepEqual(state.errors, [])
})

test("stops watching for style errors once the custom style loads", async () => {
  const state = await initializeWithCustomStyle({
    emitOnConstruct: (map) => map.emit("style.load"),
  })
  state.map.emit("error", { error: { url: STYLE_URL } })

  assert.deepEqual(state.map.setStyles, [])
  assert.deepEqual(state.errors, [])
})

test("a refreshed tile layer is requested with a fresh version", async (t) => {
  t.after(() => {
    delete globalThis.window
  })
  const { transformRequest, bumpTileVersion } = await loadedInitializer()
  const version = () =>
    new URL(
      transformRequest("/api/v1/tiles/tracks/1/2/3.mvt").url,
    ).searchParams.get("_")

  const before = version()
  bumpTileVersion("/api/v1/tiles/tracks/")

  assert.equal(before, null)
  assert.ok(version())
  assert.equal(
    new URL(
      transformRequest("/api/v1/tiles/points/1/2/3.mvt").url,
    ).searchParams.get("_"),
    null,
  )
})

test("a map without a chosen style uses the light style", async (t) => {
  t.after(() => {
    delete globalThis.window
  })
  const requested = []
  globalThis.__mapInitializerMaplibre = {
    Map: FakeMap,
    NavigationControl: class {},
    AttributionControl: class {},
  }
  const { MapInitializer } = await loadMapInitializer({
    getMapStyle: async (styleName) => {
      requested.push(styleName)
      return { version: 8, sources: {}, layers: [] }
    },
    Toast: { error: () => {} },
  })
  globalThis.window = { location: { origin: "https://app.example" } }

  await MapInitializer.initialize({}, {})

  assert.deepEqual(requested, ["light"])
})
