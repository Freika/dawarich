import assert from "node:assert/strict"
import test from "node:test"
import { DataLoader } from "controllers/maps/maplibre/data_loader"
import { MapDataManager } from "controllers/maps/maplibre/map_data_manager"
import { Toast } from "maps_maplibre/components/toast"

test("distinguish a failed layer from an empty layer and retry only that source", async (t) => {
  let retry,
    places = 0,
    visits = 0,
    west = 1
  t.mock.method(Toast, "retry", (_message, _label, cb) => {
    retry = cb
  })
  const api = {
    async fetchVisits(params) {
      if (++visits === 1) throw new Error("offline")
      assert.equal(params.sw_lng, 2)
      return []
    },
    async fetchPlaces() {
      places++
      return []
    },
  }
  const loader = new DataLoader(api, {
    placesEnabled: true,
    visitsEnabled: true,
  })
  const manager = new MapDataManager({
    dataLoader: loader,
    filterManager: { setAllVisits() {} },
    map: {
      getBounds: () => ({
        getSouth: () => 1,
        getWest: () => west,
        getNorth: () => 3,
        getEast: () => 4,
      }),
    },
  })
  manager.clearLayerErrors()
  const data = await loader.fetchMapData("a", "b")
  assert.deepEqual(data.failedSources, ["visits"])
  manager.lastLoadedData = data
  manager.offerRetry("visits", data, "a", "b")
  west = 2
  await retry()
  assert.deepEqual(data.failedSources, [])
  assert.equal(places, 1)
  assert.equal(visits, 2)
  manager.lastLoadedData = null
  await retry()
  assert.equal(visits, 2)
})

test("cancelled requests do not offer retry", async () => {
  const loader = new DataLoader(
    {
      async fetchPlaces() {
        throw new DOMException("cancelled", "AbortError")
      },
    },
    { placesEnabled: true },
  )
  const data = await loader.fetchMapData("a", "b")
  assert.deepEqual(data.failedSources, [])
})

test("late retry cannot replace visits loaded after a pan", async (t) => {
  let retry,
    west = 1
  const deferred = Promise.withResolvers()
  t.mock.method(Toast, "retry", (_message, _label, cb) => {
    retry = cb
  })
  const data = { failedSources: ["visits"] }
  const visible = [{ id: 42 }]
  const manager = new MapDataManager({
    dataLoader: new DataLoader(
      { fetchVisits: () => deferred.promise },
      { visitsEnabled: true },
    ),
    filterManager: {
      setAllVisits(visits) {
        data.visits = visits
      },
    },
    map: {
      getBounds: () => ({
        getSouth: () => 1,
        getNorth: () => 3,
        getWest: () => west,
        getEast: () => 4,
      }),
    },
  })
  manager.clearLayerErrors()
  manager.lastLoadedData = data
  manager.offerRetry("visits", data, "a", "b")
  const oldRequest = retry()
  west = 2
  manager.filterManager.setAllVisits(visible)
  deferred.resolve([])
  await oldRequest
  assert.equal(data.visits, visible)
})
