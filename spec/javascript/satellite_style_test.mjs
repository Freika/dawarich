import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"
import { validateStyleMin } from "@maplibre/maplibre-gl-style-spec"
import { Map3DLayer } from "maps_maplibre/layers/map_3d"
import { BELGIUM_ID } from "maps_maplibre/utils/aerial_sources"
import { SATELLITE_ID } from "maps_maplibre/utils/satellite"
import { getMapStyle } from "maps_maplibre/utils/style_manager"

const originalFetch = globalThis.fetch
test.before(() => {
  globalThis.fetch = async (path) => {
    assert.match(path, /^\/maps_maplibre\/styles\/(dark|light)\.json$/)
    const file = new URL(`../../public${path}`, import.meta.url)
    return new Response(await readFile(file))
  }
})
test.after(() => {
  globalThis.fetch = originalFetch
})

test("Satellite adds a single attributed imagery layer beneath roads and labels", async () => {
  const style = await getMapStyle("satellite")
  assert.deepEqual(validateStyleMin(style), [])
  assert.equal(style.sources[BELGIUM_ID], undefined)
  const source = style.sources[SATELLITE_ID]
  assert.equal(source.type, "raster")
  assert.equal(source.tileSize, 512)
  assert.equal(source.maxzoom, 13)
  assert.match(source.attribution, /mapterhorn.com\/attribution/)
  assert.deepEqual(source.tiles, [
    "https://tiles.mapterhorn.com/imagery/{z}/{x}/{y}.webp",
  ])
  const order = style.layers.map((layer) => layer.id)
  assert.ok(order.indexOf("earth") < order.indexOf(SATELLITE_ID))
  assert.ok(order.indexOf("water_river") < order.indexOf(SATELLITE_ID))
  for (const id of ["buildings", "roads_major", "places_locality"]) {
    assert.ok(order.indexOf(id) > order.indexOf(SATELLITE_ID))
  }
  assert.equal(
    style.layers[order.indexOf("places_locality")].paint["text-color"],
    "#ffffff",
  )
  assert.equal(style.terrain, undefined)
  assert.equal(style.pitch, undefined)

  const dark = await getMapStyle("dark")
  assert.equal(dark.sources[SATELLITE_ID], undefined)
  assert.notEqual(
    dark.layers.find((l) => l.id === "places_locality").paint["text-color"],
    "#ffffff",
  )
})

test("Belgian aerial photos cover the global layer below roads and labels only at local zooms", async () => {
  const style = await getMapStyle("aerial_world")
  assert.deepEqual(validateStyleMin(style), [])
  const source = style.sources[BELGIUM_ID]
  assert.deepEqual(source.bounds, [2.5, 49.45, 6.45, 51.55])
  assert.equal(source.minzoom, 13)
  assert.equal(source.maxzoom, 19)
  assert.match(source.attribution, /NGI\/IGN/)
  assert.match(source.attribution, /creativecommons.org\/licenses\/by\/4.0/)
  const url = new URL(source.tiles[0])
  assert.equal(url.origin, "https://wms.ngi.be")
  const params = url.searchParams
  assert.equal(params.get("LAYERS"), "orthoimage_coverage")
  assert.equal(params.get("BBOX"), "{bbox-epsg-3857}")
  assert.equal(params.get("CRS"), "EPSG:3857")
  assert.equal(params.get("TRANSPARENT"), "TRUE")
  assert.equal(params.get("FORMAT"), "image/png")
  assert.equal(Number(params.get("WIDTH")), source.tileSize)
  assert.equal(Number(params.get("HEIGHT")), source.tileSize)
  const ids = style.layers.map((l) => l.id)
  const index = ids.indexOf(BELGIUM_ID)
  assert.equal(style.layers[index].minzoom, source.minzoom)
  assert.ok(index > ids.indexOf(SATELLITE_ID))
  assert.ok(index < ids.indexOf("roads_major"))
  assert.ok(index < ids.indexOf("places_locality"))
  assert.equal((await getMapStyle("satellite")).sources[BELGIUM_ID], undefined)
})

test("Worldwide keeps global and Belgian imagery without sending a custom style user's area to default vector servers", async () => {
  const style = await getMapStyle("aerial_world", {
    vectorTilesUrl: "https://example.test/style.json",
  })
  assert.deepEqual(validateStyleMin(style), [])
  assert.ok(style.sources[SATELLITE_ID])
  assert.ok(style.sources[BELGIUM_ID])
  assert.equal(style.sources.protomaps, undefined)
  assert.equal(style.layers.at(-1).id, BELGIUM_ID)
})

test("Worldwide keeps global imagery under the community mosaic and regional surveys", async () => {
  const style = await getMapStyle("aerial_world", {
    hiddenTileCategories: ["roads"],
  })
  assert.deepEqual(validateStyleMin(style), [])
  const { layers, sources } = style
  const ids = layers.map(({ id }) => id)
  const global = ids.indexOf(SATELLITE_ID)
  const mosaic = ids.indexOf("dawarich-openaerialmap")
  assert.equal(mosaic, global + 1)
  assert.ok(ids.indexOf("dawarich-europe") > mosaic)
  assert.ok(ids.indexOf(BELGIUM_ID) > ids.indexOf("dawarich-europe"))
  assert.ok(ids.indexOf(BELGIUM_ID) < ids.indexOf("roads_major"))
  assert.ok(ids.indexOf(BELGIUM_ID) < ids.indexOf("places_locality"))
  assert.equal(layers[ids.indexOf("roads_major")].layout.visibility, "none")

  for (const layer of layers.filter((l) => l.type === "raster")) {
    if (layer.id === SATELLITE_ID) continue
    const source = sources[layer.source]
    assert.equal(layer.minzoom, source.minzoom)
    assert.ok(source.minzoom >= 13)
    assert.ok(source.maxzoom >= source.minzoom)
    assert.ok(source.attribution)
    if (layer.id !== "dawarich-openaerialmap") {
      assert.ok(source.tiles[0].startsWith("https://"))
      assert.equal(source.bounds.length, 4)
      assert.ok(source.bounds[0] < source.bounds[2])
      assert.ok(source.bounds[1] < source.bounds[3])
    }
  }
  // HOT serves a density grid at z0–13, so only request real photography.
  const hot = sources["dawarich-openaerialmap"]
  assert.deepEqual(hot.tiles, ["dawarich-oam://tiles/{z}/{x}/{y}"])
  assert.equal(hot.minzoom, 14)
  assert.equal(hot.tileSize, 256)
  assert.equal(hot.bounds, undefined)
  assert.equal(sources["dawarich-europe"].maxzoom, 17)
  assert.equal(sources["dawarich-us"].maxzoom, 16)
  assert.match(sources["dawarich-us"].tiles[0], /\/tile\/\{z\}\/\{y\}\/\{x\}$/)
  assert.equal(sources["dawarich-japan"].maxzoom, 18)
  for (const id of [BELGIUM_ID, "dawarich-spain", "dawarich-canaries"]) {
    const params = new URL(sources[id].tiles[0]).searchParams
    assert.equal(params.get("TRANSPARENT"), "TRUE")
    assert.equal(params.get("BBOX"), "{bbox-epsg-3857}")
  }
})

test("Worldwide works on a raster-only map without leaking sources to other styles", async () => {
  const custom = { vectorTilesUrl: "/tiles/{z}/{x}/{y}.png" }
  const world = await getMapStyle("aerial_world", custom)
  assert.deepEqual(validateStyleMin(world), [])
  assert.equal(world.sources.protomaps, undefined)
  assert.ok(world.sources["dawarich-openaerialmap"])
  assert.ok(world.sources[BELGIUM_ID])
  assert.deepEqual(
    Object.keys((await getMapStyle("satellite", custom)).sources),
    [SATELLITE_ID],
  )
  assert.deepEqual(Object.keys((await getMapStyle("dark", custom)).sources), [
    "protomaps",
  ])
})

test("Satellite respects vector URLs, category visibility and POI filters", async () => {
  const url = "https://example.test/tiles/{z}/{x}/{y}.mvt"
  const style = await getMapStyle("satellite", {
    vectorTilesUrl: url,
    hiddenTileCategories: ["roads", "buildings"],
    disabledPoiGroups: ["food_drink"],
  })
  assert.deepEqual(style.sources.protomaps.tiles, [url])
  const layer = (id) => style.layers.find((l) => l.id === id)
  assert.equal(layer("roads_major").layout.visibility, "none")
  assert.equal(layer("buildings").layout.visibility, "none")
  assert.doesNotMatch(JSON.stringify(layer("pois").filter), /restaurant/)
  const fallback = await getMapStyle("satellite", {
    vectorTilesUrl: url,
    tilesFallback: true,
  })
  assert.deepEqual(validateStyleMin(fallback), [])
  assert.equal(fallback.layers.filter((l) => l.type === "raster").length, 1)
  assert.deepEqual(fallback.sources.protomaps_custom.tiles, [url])
})

test("foreign basemaps can switch to Satellite and back without loading default vectors", async () => {
  for (const url of [
    "https://example.test/style.json",
    "/tiles/{z}/{x}/{y}.png",
  ]) {
    const options = { vectorTilesUrl: url }
    const satellite = await getMapStyle("satellite", options)
    assert.deepEqual(validateStyleMin(satellite), [])
    assert.deepEqual(Object.keys(satellite.sources), [SATELLITE_ID])
    const original = await getMapStyle("light", options)
    if (url.endsWith(".json")) assert.equal(original, url)
    else assert.deepEqual(original.sources.protomaps.tiles, [url])
  }
})

for (const name of ["satellite", "aerial_world"]) {
  test(`3D terrain preserves ${name} tiles through the return to 2D`, async () => {
    const style = await getMapStyle(name, {
      hiddenTileCategories: ["buildings"],
    })
    const map = {
      getLayersOrder: () => style.layers.map((l) => l.id),
      getSource: (id) => style.sources[id],
      getTerrain: () => ({ source: "custom-terrain" }),
      on() {},
      off() {},
      addSource: () => assert.fail("duplicate imagery source"),
      addLayer: () => assert.fail("duplicate imagery or hidden buildings"),
    }
    const layer = new Map3DLayer(map, style.layers)
    layer.add("terrain")
    layer.remove()
    assert.ok(map.getSource(SATELLITE_ID))
    if (name === "aerial_world") {
      assert.ok(map.getSource(BELGIUM_ID))
      assert.ok(map.getSource("dawarich-europe"))
    }
  })
}
