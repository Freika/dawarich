import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"
import { expression, validateStyleMin } from "@maplibre/maplibre-gl-style-spec"
import { Map3DControl } from "maps_maplibre/components/map_3d_control"
import { Map3DLayer } from "maps_maplibre/layers/map_3d"

const light = JSON.parse(
  await readFile(
    new URL("../../public/maps_maplibre/styles/light.json", import.meta.url),
    "utf8",
  ),
)
const buildings = light.layers.find((layer) => layer.id === "buildings")

function fakeMap(basemap = [buildings]) {
  const events = new Map()
  const sources = new Map()
  const layers = [...basemap]
  return {
    layers,
    sources,
    on: (name, fn) => events.set(name, fn),
    off: (name) => events.delete(name),
    emit: (name, event) => events.get(name)?.(event),
    getStyle: () => ({ layers: [...layers] }),
    getLayersOrder: () => layers.map(({ id }) => id),
    getLayer: (id) => layers.find((layer) => layer.id === id),
    addLayer(layer, before) {
      layers.splice(
        before ? layers.indexOf(this.getLayer(before)) : layers.length,
        0,
        layer,
      )
    },
    removeLayer(id) {
      layers.splice(layers.indexOf(this.getLayer(id)), 1)
    },
    getSource: (id) => sources.get(id),
    addSource: (id, source) => sources.set(id, source),
    removeSource: (id) => sources.delete(id),
    getTerrain() {
      return this.terrain
    },
    setTerrain(terrain) {
      this.terrain = terrain
    },
    easeTo({ pitch }) {
      this.pitch = pitch
    },
  }
}

test("the 3D layer uses real Protomaps heights and stays below labels", () => {
  const map = fakeMap(light.layers)
  const scene = new Map3DLayer(map, light.layers)
  scene.add("buildings")
  assert.equal(map.sources.size, 0)
  const extrusion = map.getLayer("dawarich-3d-buildings")
  assert.equal(extrusion.minzoom, 15)
  assert.deepEqual(extrusion.filter, buildings.filter)
  assert.ok(
    map.layers.indexOf(extrusion) <
      map.layers.findIndex((l) => l.type === "symbol"),
  )
  assert.deepEqual(validateStyleMin({ ...light, layers: map.layers }), [])
  const height = expression.createExpression(
    extrusion.paint["fill-extrusion-height"],
    "layers[0].paint.fill-extrusion-height",
  )
  assert.equal(height.result, "success")
  const evaluate = (properties) => height.value.evaluate({}, { properties })
  assert.equal(evaluate({ height: 45, min_height: 5 }), 45)
  assert.equal(evaluate({}), 6)
  assert.equal(evaluate({ height: "bad" }), 6)
  assert.equal(evaluate({ height: -4, min_height: 9 }), 9)
  scene.remove()
  assert.deepEqual(map.layers, light.layers)
})

test("hidden buildings and custom terrain are respected in terrain mode", () => {
  const hidden = { ...buildings, layout: { visibility: "none" } }
  const map = fakeMap([hidden])
  const scene = new Map3DLayer(map, [hidden])
  map.setTerrain({ source: "my-dem" })
  map.addLayer({ id: "tracks" })
  scene.add("terrain")
  assert.deepEqual(
    map.layers.map((l) => l.id),
    ["buildings", "tracks"],
  )
  assert.equal(map.sources.size, 0)
  scene.remove()
  assert.equal(map.getTerrain().source, "my-dem")
  assert.equal(map.sources.size, 0)
  assert.deepEqual(
    map.layers.map((l) => l.id),
    ["buildings", "tracks"],
  )
})

test("terrain adds elevation only and keeps the selected raster map and tracks", () => {
  const basemap = [
    { id: "label", type: "symbol" },
    { id: "custom", type: "raster" },
  ]
  const map = fakeMap(basemap)
  map.addLayer({ id: "tracks" })
  const scene = new Map3DLayer(map, basemap)
  scene.add("terrain")
  assert.deepEqual(map.getLayersOrder(), ["label", "custom", "tracks"])
  assert.deepEqual(
    [...map.sources.values()].map((s) => s.type),
    ["raster-dem"],
  )
  scene.remove()
  assert.deepEqual(map.getLayersOrder(), ["label", "custom", "tracks"])
})

test("terrain errors are isolated to the active scene and cleanup leaves app data intact", () => {
  const map = fakeMap()
  let errors = 0
  const scene = new Map3DLayer(map, [buildings], () => errors++)
  map.addSource("points", {})
  scene.add("terrain")
  const id = map.getTerrain().source
  assert.equal(map.getSource(id).encoding, "terrarium")
  map.emit("error", { sourceId: "points" })
  assert.equal(errors, 0)
  map.emit("error", { sourceId: id })
  assert.equal(errors, 1)
  scene.remove()
  assert.equal(map.getTerrain(), null)
  assert.deepEqual([...map.sources.keys()], ["points"])
  map.emit("error", { sourceId: id })
  assert.equal(errors, 1)
})

test("the 3D control toggles in place, survives style swaps and restores 2D", (t) => {
  const element = () => ({
    dataset: {},
    addEventListener() {},
    removeEventListener() {},
    append() {},
    remove() {},
    setAttribute() {},
  })
  const select = {
    ...element(),
    selectedOptions: [element()],
    querySelector: element,
  }
  const previous = globalThis.document
  globalThis.document = { createElement: element }
  t.after(() => {
    globalThis.document = previous
  })
  const map = fakeMap()
  const control = new Map3DControl(
    { dataset: {}, querySelector: () => select },
    null,
  )
  control.onAdd(map)
  assert.equal(select.value, "off")
  assert.equal(map.sources.size, 0)
  control.toggle()
  assert.equal(select.value, "buildings")
  assert.equal(map.sources.size, 0)
  select.value = "terrain"
  control.changeMode()
  assert.equal(map.pitch, 55)
  map.layers.splice(0, map.layers.length, {
    ...buildings,
    id: "poster_buildings",
  })
  map.sources.clear()
  map.setTerrain(null)
  map.emit("style.load")
  assert.ok(map.getLayer("dawarich-3d-poster_buildings"))
  assert.equal(map.sources.size, 1)
  control.toggle()
  assert.equal(map.pitch, 0)
  assert.equal(map.layers.length, 1)
  assert.equal(map.sources.size, 0)
  control.onRemove()
})
