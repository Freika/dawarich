import { aerialSources } from "maps_maplibre/utils/aerial_sources"

export const SATELLITE_ID = "dawarich-satellite"
export const MAPTERHORN_ATTRIBUTION =
  '<a href="https://mapterhorn.com/attribution">© Mapterhorn</a>'

export function satelliteSource() {
  return {
    type: "raster",
    tiles: ["https://tiles.mapterhorn.com/imagery/{z}/{x}/{y}.webp"],
    tileSize: 512,
    // The global archive ends at z13. Overzoom it for street-level views.
    maxzoom: 13,
    attribution: MAPTERHORN_ATTRIBUTION,
  }
}

// Keep the land and water polygons underneath as a fallback for missing
// imagery. Draw the existing roads, footprints and labels on top so their
// visibility settings and the 3D building layer still work.
export function addSatelliteImagery(style, styleName) {
  const underlay = []
  const overlays = []
  for (const layer of style.layers) {
    if (layer.type === "symbol") {
      if (layer.layout?.["text-field"]) {
        layer.paint = {
          ...layer.paint,
          "text-color": "#ffffff",
          "text-halo-color": "rgba(10, 20, 30, 0.9)",
          "text-halo-width": 1.5,
        }
      }
    } else if (layer.type === "line" && layer["source-layer"] !== "water") {
      const casing = layer.id.includes("casing")
      layer.paint = {
        ...layer.paint,
        "line-color": casing ? "#17202a" : "#ffffff",
        "line-opacity": casing ? 0.2 : 0.35,
      }
    } else if (layer["source-layer"] === "buildings") {
      layer.paint = {
        ...layer.paint,
        "fill-color": "#e2e8f0",
        "fill-opacity": 0.14,
      }
    } else {
      underlay.push(layer)
      continue
    }
    overlays.push(layer)
  }

  style.sources[SATELLITE_ID] = satelliteSource()
  underlay.push({ id: SATELLITE_ID, type: "raster", source: SATELLITE_ID })
  for (const [id, source] of Object.entries(aerialSources(styleName))) {
    style.sources[id] = source
    underlay.push({
      id,
      type: "raster",
      source: id,
      minzoom: source.minzoom,
    })
  }
  style.layers = [...underlay, ...overlays]
  return style
}
