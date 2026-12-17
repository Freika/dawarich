import assert from "node:assert/strict"
import test from "node:test"
import { DataLoader } from "controllers/maps/maplibre/data_loader"

test("each load reuses the visits and places sent to the map", async () => {
  const place = {
    id: 1,
    latitude: 10,
    longitude: 10,
    tags: [{ color: "#123456" }],
  }
  const loader = new DataLoader(
    {
      fetchVisits: async () => [{ id: 1, place }],
      fetchPlaces: async () => [place],
    },
    { visitsEnabled: true, placesEnabled: true },
  )
  const layers = {}
  const data = await loader.fetchMapData("start", "end", {
    onLayerData: (name, fc) => {
      layers[name] = fc
    },
  })
  assert.equal(data.placesGeoJSON, layers.places)
  assert.equal(data.visitsGeoJSON, layers.visits)
  assert.equal(data.placesGeoJSON.features.length, 2)
  assert.equal(data.visitsGeoJSON.features.length, 1)
  const next = await loader.fetchMapData("start", "end")
  assert.notEqual(next.placesGeoJSON, data.placesGeoJSON)
  assert.deepEqual(next.visitsGeoJSON, data.visitsGeoJSON)
})
