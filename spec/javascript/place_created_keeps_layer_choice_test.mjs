import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"

const read = (path) =>
  readFile(new URL(`../../app/javascript/${path}`, import.meta.url), "utf8")
const strip = (source) => source.replace(/^import[\s\S]*?from "[^"]+"\n/gm, "")

const { PlacesManager, saved } = await import(
  `data:text/javascript;base64,${Buffer.from(`
    export const saved = []
    const SettingsManager = { updateSetting: (...args) => saved.push(args) }
    ${strip(await read("controllers/maps/maplibre/places_tag_filters.js")).replace(/^export /gm, "")}
    ${strip(await read("controllers/maps/maplibre/places_manager.js"))}
  `).toString("base64")}`
)

function setup({ visible, loaded = [] }) {
  saved.length = 0
  const layer = {
    visible,
    data: { features: loaded.map((id) => ({ properties: { id } })) },
    show() {
      this.visible = true
    },
    update(data) {
      this.data = data
    },
  }
  const controller = {
    settings: { placesEnabled: visible },
    api: { fetchPrivacyZones: async () => ({ failed: true }) },
    dataLoader: {
      placesToGeoJSON: (places) => ({
        features: places.map((place) => ({ properties: { id: place.id } })),
      }),
    },
    layerManager: { getLayer: () => layer },
    hasPlacesToggleTarget: true,
    placesToggleTarget: { checked: visible },
  }
  return { manager: new PlacesManager(controller), layer, controller }
}

const shownIds = (layer) =>
  layer.data.features.map((feature) => feature.properties.id)

test("with the Places layer off, only the new place shows and the layer stays off", async () => {
  // Loaded while the layer was on, then switched off.
  const { manager, layer, controller } = setup({
    visible: false,
    loaded: [1, 2],
  })

  await manager.handlePlaceCreated({ detail: { place: { id: 7 } } })

  assert.equal(layer.visible, true)
  assert.deepEqual(shownIds(layer), [7])

  await manager.handlePlaceCreated({ detail: { place: { id: 8 } } })
  assert.deepEqual(shownIds(layer), [7, 8])
  assert.equal(controller.placesToggleTarget.checked, false)
  assert.deepEqual(saved, [])
  assert.equal(controller.settings.placesEnabled, false)
})

test("with the Places layer on, the new place joins the others", async () => {
  const { manager, layer } = setup({ visible: true, loaded: [1, 2] })

  await manager.handlePlaceCreated({ detail: { place: { id: 7 } } })

  assert.deepEqual(shownIds(layer), [1, 2, 7])
  assert.deepEqual(saved, [])
})

test("switching the Places layer by hand is still saved", async () => {
  const { manager } = setup({ visible: true })
  manager.layerManager.getLayer().hide = () => {}

  await manager.togglePlaces({ target: { checked: false } })

  assert.deepEqual(saved, [["placesEnabled", false]])
})
