import { openAerialMapTiles } from "maps_maplibre/utils/open_aerial_map"

// Detailed imagery is optional. Every layer sits above the global mosaic,
// so a missing tile or transparent border reveals the next source below.
export const BELGIUM_ID = "dawarich-belgium-ortho"

const CC_BY =
  '<a href="https://creativecommons.org/licenses/by/4.0/">CC BY 4.0</a>'

function orthophoto(url, layer, bounds, attribution) {
  return {
    type: "raster",
    tiles: [
      `${url}?SERVICE=WMS&VERSION=1.3.0&REQUEST=GetMap` +
        `&LAYERS=${layer}&STYLES=&CRS=EPSG:3857&FORMAT=image/png` +
        "&TRANSPARENT=TRUE&WIDTH=512&HEIGHT=512&BBOX={bbox-epsg-3857}",
    ],
    tileSize: 512,
    bounds,
    minzoom: 13,
    maxzoom: 19,
    attribution: `${attribution} ${CC_BY}`,
  }
}

function belgium() {
  return orthophoto(
    "https://wms.ngi.be/inspire/ortho/service",
    "orthoimage_coverage",
    [2.5, 49.45, 6.45, 51.55],
    '<a href="https://www.geo.be/catalog/details/29238f19-ac79-4a4a-a797-5490226381ec">© NGI/IGN Belgium</a>',
  )
}

function spain(bounds) {
  return orthophoto(
    "https://www.ign.es/wms-inspire/pnoa-ma",
    "OI.OrthoimageCoverage",
    bounds,
    '<a href="https://www.scne.es/productos.php">PNOA MA · scne.es</a>',
  )
}

function usgs(bounds) {
  return {
    type: "raster",
    tiles: [
      "https://basemap.nationalmap.gov/arcgis/rest/services/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}",
    ],
    tileSize: 256,
    bounds,
    minzoom: 14,
    // The imagery cache ends at 1:9,028 even though the grid lists more levels.
    maxzoom: 16,
    attribution:
      '<a href="https://www.usgs.gov/programs/national-geospatial-program/national-map">USDA, USGS The National Map</a>',
  }
}

export function aerialSources(styleName) {
  if (styleName !== "aerial_world") return {}

  // Draw regional surveys over the community mosaic. Split distant territories
  // so panning through unrelated countries doesn't query the regional servers.
  return {
    "dawarich-openaerialmap": {
      type: "raster",
      tiles: openAerialMapTiles(),
      tileSize: 256,
      // Below z14 OpenAerialMap serves a coverage grid, not photographs.
      minzoom: 14,
      maxzoom: 20,
      attribution: `<a href="https://openaerialmap.org/about/">© Open Imagery Network contributors</a> ${CC_BY}`,
    },
    "dawarich-europe": {
      type: "raster",
      tiles: [
        "https://tiles.versatiles.org/tiles/satellite-raster/{z}/{x}/{y}",
      ],
      tileSize: 512,
      bounds: [-9.6, 34.5, 34.7, 59.9],
      minzoom: 13,
      maxzoom: 17,
      attribution:
        '<a href="https://versatiles.org/sources/">VersaTiles sources</a>',
    },
    "dawarich-us": usgs([-125, 24.3, -66.8, 49.4]),
    "dawarich-alaska": usgs([-180, 51, -129.9, 71.5]),
    "dawarich-hawaii": usgs([-160.4, 18.8, -154.7, 22.3]),
    "dawarich-puerto-rico": usgs([-68, 17.8, -65.2, 18.6]),
    "dawarich-japan": {
      type: "raster",
      tiles: [
        "https://cyberjapandata.gsi.go.jp/xyz/seamlessphoto/{z}/{x}/{y}.jpg",
      ],
      tileSize: 256,
      bounds: [122.9, 24, 146, 45.6],
      minzoom: 14,
      maxzoom: 18,
      attribution:
        '<a href="https://maps.gsi.go.jp/development/ichiran.html">GSI Japan · 国土地理院</a> · GRUS画像（© Axelspace）',
    },
    "dawarich-spain": spain([-9.4, 35, 4.4, 43.9]),
    "dawarich-canaries": spain([-18.3, 27.5, -13.3, 29.5]),
    [BELGIUM_ID]: belgium(),
  }
}
