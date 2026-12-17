import assert from "node:assert/strict"
import test from "node:test"
import { HexagonLayer } from "maps_maplibre/layers/hexagon_layer"
import { ProgressiveLoader } from "maps_maplibre/utils/progressive_loader"

for (const size of [0, 1000, 1001, 2501, 100000, 100001]) {
  test(`H3 reads exactly the permitted pages for ${size} points`, async () => {
    const pages = []
    const loader = new ProgressiveLoader({ onProgress() {} })
    const result = await loader.load(
      async ({ page, per_page }) => {
        pages.push(page)
        return {
          data: Array(Math.min(per_page, size - (page - 1) * per_page)).fill(
            page,
          ),
          totalPages: Math.ceil(size / per_page),
        }
      },
      { batchSize: 1000, maxPoints: 100000, maxConcurrent: 3 },
    )
    assert.deepEqual(result, {
      loaded: Math.min(size, 100000),
      truncated: size > 100000,
    })
    assert.equal(pages.length, Math.max(1, Math.ceil(result.loaded / 1000)))
  })
}

test("zoom during out-of-order responses keeps every observation once", async () => {
  let zoom = 8
  let release
  const map = { getZoom: () => zoom, on() {}, getSource() {} }
  const api = {
    async fetchPoints({ page }) {
      if (page === 2)
        await new Promise((resolve) => {
          release = resolve
        })
      if (page === 3) {
        zoom = 12
        layer._handleZoomEnd()
        release()
      }
      return {
        points: Array(page === 3 ? 501 : 1000).fill({
          latitude: 10,
          longitude: 10,
        }),
        totalPages: 3,
      }
    },
  }
  const layer = new HexagonLayer(map, { api })
  await layer.load({ start_at: "2024-01-01", end_at: "2024-01-02" })
  assert.equal(layer.data.features[0].properties.count, 2501)
  assert.equal(layer.currentRes, 8)
})

test("discard the in-flight group on cancellation", async () => {
  const seen = []
  const loader = new ProgressiveLoader({
    onProgress: ({ newData }) => seen.push(...newData),
  })
  await loader.load(
    async ({ page }) => {
      if (page === 2) loader.cancel()
      return { data: [page], totalPages: 6 }
    },
    { batchSize: 1, maxPoints: 6, maxConcurrent: 2 },
  )
  assert.deepEqual(seen, [1])
})

test("cancelling H3 during a delayed response clears its badge once", async () => {
  const started = Promise.withResolvers()
  const deferred = Promise.withResolvers()
  let hides = 0
  const layer = new HexagonLayer(
    { getZoom: () => 6, on() {}, getSource() {} },
    {
      loadingBadge: {
        show() {},
        hide() {
          hides++
        },
      },
      api: {
        fetchPoints() {
          started.resolve()
          return deferred.promise
        },
      },
    },
  )
  const pending = layer.load({ start_at: "a", end_at: "b" })
  await started.promise
  layer.cancel()
  assert.equal(hides, 1)
  deferred.resolve({ points: [], totalPages: 1 })
  await pending
  assert.equal(hides, 1)
})
