import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"

const source = (
  await readFile(
    new URL(
      "../../app/javascript/controllers/place_location_controller.js",
      import.meta.url,
    ),
    "utf8",
  )
).replace(/^import[\s\S]*?from "[^"]+"\n/gm, "")
const { default: PlaceLocationController } = await import(
  `data:text/javascript;base64,${Buffer.from(`
    class Controller {}
    const MapInitializer = {
      initialize: async (_container, options) => {
        globalThis.__placeTest.options = options
        return { on() {}, remove() {}, easeTo() {} }
      },
    }
    const maplibregl = {
      Marker: class {
        constructor() { globalThis.__placeTest.markers.push(this) }
        setLngLat(lngLat) { this.lngLat = lngLat; return this }
        addTo() { return this }
        on() { return this }
        remove() {}
      },
    }
    ${source}
  `).toString("base64")}`
)

function field(value = "") {
  return { value, dispatchEvent() {} }
}

function controller({ latitude = 0, longitude = 0 } = {}) {
  globalThis.__placeTest = { markers: [] }
  const c = new PlaceLocationController()
  Object.assign(c, {
    mapTarget: {},
    latitudeValue: latitude,
    longitudeValue: longitude,
    editableValue: true,
    hasLatitudeTarget: true,
    latitudeTarget: field(),
    longitudeTarget: field(),
    hasCoordinatesTarget: false,
  })
  return c
}

test("an empty home picker shows the world with no pin until a spot is picked", async () => {
  const c = controller()

  await c.connect()

  assert.equal(globalThis.__placeTest.options.zoom, 1)
  assert.equal(globalThis.__placeTest.markers.length, 0)

  c.setCoordinates({ lat: 52.52, lng: 13.405 })

  assert.equal(globalThis.__placeTest.markers.length, 1)
  assert.deepEqual(globalThis.__placeTest.markers[0].lngLat, [13.405, 52.52])
})

test("a picker with a saved spot opens on it with its pin", async () => {
  await controller({ latitude: 52.52, longitude: 13.405 }).connect()

  assert.deepEqual(globalThis.__placeTest.options.center, [13.405, 52.52])
  assert.equal(globalThis.__placeTest.options.zoom, 14)
  assert.deepEqual(globalThis.__placeTest.markers[0].lngLat, [13.405, 52.52])
})
