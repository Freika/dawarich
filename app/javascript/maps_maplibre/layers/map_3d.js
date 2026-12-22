import { MAPTERHORN_ATTRIBUTION } from "maps_maplibre/utils/satellite"

const DEM = "dawarich-3d-terrain"

function buildingLayer(footprint) {
  // Protomaps has individual buildings from z15. Use a modest two-storey
  // estimate only where OSM has no height, and keep raised parts above ground.
  const base = ["max", 0, ["to-number", ["get", "min_height"], 0]]
  const height = [
    "max",
    base,
    ["to-number", ["coalesce", ["get", "height"], 6], 6],
  ]
  return {
    id: `dawarich-3d-${footprint.id}`,
    source: footprint.source,
    "source-layer": "buildings",
    type: "fill-extrusion",
    minzoom: Math.max(15, footprint.minzoom || 0),
    filter: footprint.filter,
    paint: {
      "fill-extrusion-color": footprint.paint["fill-color"],
      "fill-extrusion-base": base,
      "fill-extrusion-height": height,
      "fill-extrusion-opacity": 0.85,
    },
  }
}

// Only own the layers and sources added for this view. In particular a custom
// style may already provide terrain, and setStyle replaces the whole stack.
export class Map3DLayer {
  constructor(map, basemap, onError) {
    this.map = map
    this.basemap = basemap
    this.onError = onError
    this.layers = []
    this.sources = new Map()
  }

  // A fallback style can have several stacks of tiles and labels. Insert
  // above the topmost basemap geometry but below its labels and app overlays.
  beforeLayer() {
    const top = this.basemap.findLast((layer) => layer.type !== "symbol")
    const order = this.map.getLayersOrder()
    return order[order.indexOf(top?.id) + 1]
  }

  add(mode) {
    const { map, basemap } = this
    const beforeId = this.beforeLayer()
    if (mode === "terrain" && !map.getTerrain()) {
      this.addSource(DEM, {
        type: "raster-dem",
        tiles: ["https://tiles.mapterhorn.com/{z}/{x}/{y}.webp"],
        encoding: "terrarium",
        tileSize: 512,
        maxzoom: 12,
        attribution: MAPTERHORN_ATTRIBUTION,
      })
      map.setTerrain({ source: DEM, exaggeration: 1 })
    }

    for (const layer of basemap) {
      if (
        layer.type === "fill" &&
        layer["source-layer"] === "buildings" &&
        ["protomaps", "protomaps_custom"].includes(layer.source) &&
        layer.layout?.visibility !== "none" &&
        layer.paint?.["fill-color"]
      ) {
        this.addLayer(buildingLayer(layer), beforeId)
      }
    }
    map.on("error", this.sourceError)
  }

  sourceError = (event) => {
    if (this.sources.has(event.sourceId)) this.onError()
  }

  addSource(id, source) {
    if (this.map.getSource(id)) throw new Error("3D source already exists")
    this.map.addSource(id, source)
    this.sources.set(id, this.map.getSource(id))
  }

  addLayer(layer, beforeId) {
    if (this.map.getLayer(layer.id)) throw new Error("3D layer already exists")
    this.map.addLayer(layer, beforeId)
    this.layers.push(this.map.getLayer(layer.id))
  }

  remove() {
    const { map } = this
    map.off("error", this.sourceError)
    // A style replacement already removed the previous layers and sources.
    for (const layer of this.layers) {
      if (layer && map.getLayer(layer.id) === layer) map.removeLayer(layer.id)
    }
    for (const [id, source] of this.sources) {
      if (map.getSource(id) !== source) continue
      if (map.getTerrain()?.source === id) map.setTerrain(null)
      map.removeSource(id)
    }
  }
}
