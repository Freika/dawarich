import { addProtocol } from "maplibre-gl"
import { PMTiles } from "pmtiles"

const FOOTPRINTS =
  "https://s3.amazonaws.com/oin-hotosm-prod/global-data.pmtiles"

// A single z13 footprint tile covers many individual photographs. Share its
// lookup across concurrent requests, without tying it to any one tile's abort.
export function openAerialMapLoader(index) {
  const coverage = new Map()
  function covered(x, y) {
    const key = `${x}/${y}`
    const cached = coverage.get(key)
    if (cached && cached.until > Date.now()) return cached.promise

    // Coverage is only an optimization. If the index is unavailable, let
    // the imagery service answer with a photo or an empty HTTP 204.
    const promise = index
      .getZxy(13, x, y, AbortSignal.timeout(3000))
      .then(Boolean)
      .catch(() => true)
    if (coverage.size >= 64) coverage.delete(coverage.keys().next().value)
    coverage.set(key, { promise, until: Date.now() + 15 * 60 * 1000 })
    return promise
  }

  return async ({ url }, { signal }) => {
    const tile = /^dawarich-oam:\/\/tiles\/(\d+)\/(\d+)\/(\d+)$/.exec(url)
    if (!tile) throw new Error("Invalid OpenAerialMap tile")
    const [z, x, y] = tile.slice(1).map(Number)
    if (z < 14 || z > 20 || x >= 2 ** z || y >= 2 ** z) {
      throw new Error("OpenAerialMap tile out of bounds")
    }
    const shift = z - 13
    signal.throwIfAborted()
    const available = await waitForCoverage(
      covered(x >> shift, y >> shift),
      signal,
    )
    signal.throwIfAborted()
    if (!available) return { data: new ArrayBuffer(0) }

    const response = await fetch(
      `https://global.imagery.hotosm.org/${z}/${x}/${y}.png`,
      { signal },
    )
    if (!response.ok) throw new Error(`OpenAerialMap HTTP ${response.status}`)
    return {
      data: await response.arrayBuffer(),
      cacheControl: response.headers.get("cache-control"),
      expires: response.headers.get("expires"),
    }
  }
}

// Cancel just this waiter. Other tiles may still need the same footprint.
async function waitForCoverage(coverage, signal) {
  let abort
  const cancelled = new Promise((_, reject) => {
    abort = () => reject(signal.reason)
    signal.addEventListener("abort", abort, { once: true })
  })
  try {
    return await Promise.race([coverage, cancelled])
  } finally {
    signal.removeEventListener("abort", abort)
  }
}

let registered = false

export function openAerialMapTiles() {
  if (!registered) {
    addProtocol("dawarich-oam", openAerialMapLoader(new PMTiles(FOOTPRINTS)))
    registered = true
  }
  return ["dawarich-oam://tiles/{z}/{x}/{y}"]
}
