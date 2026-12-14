import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"

const startupSource = (
  await readFile(
    new URL(
      "../../app/javascript/controllers/maps/maplibre/map_startup.js",
      import.meta.url,
    ),
    "utf8",
  )
).replace(/^import[\s\S]*?from "[^"]+"\n/gm, "")
const startup = await import(
  `data:text/javascript;base64,${Buffer.from(`
    const MapInitializer = {
      initialize: async (_container, options) => {
        globalThis.__homeTest.options = options
        return { on() {}, remove() {} }
      },
    }
    const maplibregl = {
      Marker: class {
        constructor(options) { globalThis.__homeTest.marker = { options } }
        setLngLat(lngLat) { globalThis.__homeTest.marker.lngLat = lngLat; return this }
        getElement() { return { setAttribute: (name, value) => { globalThis.__homeTest.marker[name] = value } } }
        addTo() { globalThis.__homeTest.marker.added = true; return this }
      },
    }
    // The last view is stored per user, under the cache scope.
    const loadLastView = (scope) =>
      scope === "scope-1" ? { center: [0, 20], zoom: 1 } : null
    const saveView = () => {}
    const syncSidebarLayout = () => {}
    ${startupSource}
  `).toString("base64")}`
)

function controller(homePosition) {
  globalThis.__homeTest = {}
  return {
    settings: {},
    cacheScopeValue: "scope-1",
    hasHomePositionValue: Boolean(homePosition),
    homePositionValue: homePosition || {},
  }
}

test("a user without points opens the map on their Home, marked, instead of the last zoomed-out view", async () => {
  await startup.initializeMap(
    controller({ longitude: 13.405, latitude: 52.52, name: "Home" }),
  )

  assert.deepEqual(globalThis.__homeTest.options.center, [13.405, 52.52])
  assert.equal(globalThis.__homeTest.options.zoom, 13)
  assert.deepEqual(globalThis.__homeTest.marker.lngLat, [13.405, 52.52])
  assert.equal(globalThis.__homeTest.marker["aria-label"], "Home")
  assert.equal(globalThis.__homeTest.marker.added, true)
})

test("without a Home the map keeps reopening on the last view, with no marker", async () => {
  await startup.initializeMap(controller(null))

  assert.deepEqual(globalThis.__homeTest.options.center, [0, 20])
  assert.equal(globalThis.__homeTest.options.zoom, 1)
  assert.equal(globalThis.__homeTest.marker, undefined)
})
