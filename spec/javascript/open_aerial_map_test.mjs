import assert from "node:assert/strict"
import test from "node:test"
import { openAerialMapLoader } from "maps_maplibre/utils/open_aerial_map"

function request(x, y, z = 16) {
  return { url: `dawarich-oam://tiles/${z}/${x}/${y}` }
}

test("OpenAerialMap shares a missing footprint lookup and skips image downloads", async (t) => {
  const index = { getZxy: t.mock.fn(async () => undefined) }
  const load = openAerialMapLoader(index)
  const fetch = t.mock.method(globalThis, "fetch", async () => {
    throw new Error("Unnecessary photo request")
  })
  const results = await Promise.all([
    load(request(123, 456), new AbortController()),
    load(request(124, 457), new AbortController()),
  ])
  assert.equal(fetch.mock.callCount(), 0)
  assert.equal(index.getZxy.mock.callCount(), 1)
  assert.deepEqual(
    index.getZxy.mock.calls[0].arguments.slice(0, 3),
    [13, 15, 57],
  )
  for (const result of results) assert.equal(result.data.byteLength, 0)
})

test("OpenAerialMap fetches only covered photographs and honors tile cancellation", async (t) => {
  const load = openAerialMapLoader({
    getZxy: async () => ({ data: new ArrayBuffer(8) }),
  })
  const controller = new AbortController()
  const cancelled = new AbortController()
  const fetch = t.mock.method(
    globalThis,
    "fetch",
    async () =>
      new Response("photo", { headers: { "cache-control": "max-age=600" } }),
  )
  const aborted = load(request(124, 457), cancelled)
  cancelled.abort()
  const result = await load(request(123, 456), controller)
  await assert.rejects(aborted, { name: "AbortError" })
  assert.equal(fetch.mock.callCount(), 1)
  const [url, options] = fetch.mock.calls[0].arguments
  assert.equal(url, "https://global.imagery.hotosm.org/16/123/456.png")
  assert.equal(options.signal, controller.signal)
  assert.equal(result.cacheControl, "max-age=600")
  assert.equal(new TextDecoder().decode(result.data), "photo")
})

test(
  "Cancelling one tile stops its wait before shared coverage resolves",
  { timeout: 2000 },
  async (t) => {
    let finishLookup
    const index = {
      getZxy: t.mock.fn(
        () =>
          new Promise((resolve) => {
            finishLookup = resolve
          }),
      ),
    }
    const load = openAerialMapLoader(index)
    const controller = new AbortController()
    const first = load(request(123, 456), controller)
    const second = load(request(124, 457), new AbortController())

    controller.abort()
    await assert.rejects(first, { name: "AbortError" })
    assert.equal(index.getZxy.mock.callCount(), 1)
    assert.equal(index.getZxy.mock.calls[0].arguments[3].aborted, false)
    finishLookup(undefined)
    assert.equal((await second).data.byteLength, 0)
  },
)

test("An unavailable footprint index still allows photos and empty responses", async (t) => {
  const load = openAerialMapLoader({
    getZxy: async () => {
      throw new Error("index offline")
    },
  })
  const fetch = t.mock.method(
    globalThis,
    "fetch",
    async () => new Response(null, { status: 204 }),
  )
  const result = await load(request(123, 456), new AbortController())
  assert.equal(fetch.mock.callCount(), 1)
  assert.equal(result.data.byteLength, 0)
})

test("The imagery protocol refuses overview grids, invalid coordinates and foreign URLs", async () => {
  const load = openAerialMapLoader({
    getZxy: () => assert.fail("Unexpected lookup"),
  })
  for (const tile of [
    request(0, 0, 13),
    request(1, 1, 21),
    request(16384, 0, 14),
    request(0, 16384, 14),
    { url: "dawarich-oam://another.host/14/1/1" },
  ]) {
    await assert.rejects(
      load(tile, new AbortController()),
      /OpenAerialMap tile/,
    )
  }
})
