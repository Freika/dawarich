import assert from "node:assert/strict"
import test from "node:test"
import { strippedSource } from "./support/stripped_source.mjs"

const withoutImports = await strippedSource(
  "controllers/maps/maplibre/layer_manager.js",
)
const moduleUrl = `data:text/javascript;base64,${Buffer.from(withoutImports).toString("base64")}`
const { LayerManager } = await import(moduleUrl)

function orderedMap(existing) {
  const order = [...existing]
  return {
    order,
    getLayer: (id) => order.includes(id),
    addLayer: (config) => order.push(config.id),
    moveLayer(id, beforeId) {
      order.splice(order.indexOf(id), 1)
      order.splice(order.indexOf(beforeId), 0, id)
    },
  }
}

test("draws Place boundaries below Visit markers", () => {
  const map = orderedMap(["tracks", "visits"])
  globalThis.PlacesLayer = class {
    constructor(layerMap) {
      this.map = layerMap
    }

    add() {
      for (const id of [
        "places-radius-fill",
        "places-radius-outline",
        "places",
        "places-labels",
      ]) {
        this.map.addLayer({ id })
      }
    }
  }
  const manager = { map, layers: {}, settings: {} }

  LayerManager.prototype._addPlacesLayer.call(manager, {})

  assert.deepEqual(map.order, [
    "tracks",
    "places-radius-fill",
    "places-radius-outline",
    "visits",
    "places",
    "places-labels",
  ])
})

test("does not open a Place from clicks inside its boundary fill", () => {
  const subscriptions = []
  const manager = {
    map: { on: (...args) => subscriptions.push(args.slice(0, 2)) },
    eventHandlersSetup: false,
    eventHandlerCleanups: [],
  }

  LayerManager.prototype.setupLayerEventHandlers.call(manager, {})

  assert.ok(
    subscriptions.some(
      ([event, layer]) =>
        event === "click" && layer === "places-radius-outline",
    ),
  )
  assert.ok(!subscriptions.some(([, layer]) => layer === "places-radius-fill"))
})

test("a map load switches the Places layer off again after a new place had shown it", () => {
  const calls = []
  const placesLayer = {
    update: () => calls.push("update"),
    hide: () => calls.push("hide"),
  }
  const load = (placesEnabled) => {
    calls.length = 0
    globalThis.SettingsManager = { getSetting: () => placesEnabled }
    LayerManager.prototype._addPlacesLayer.call({ layers: { placesLayer } }, {})
    return [...calls]
  }

  assert.deepEqual(load(false), ["update", "hide"])
  assert.deepEqual(load(true), ["update"])
})
