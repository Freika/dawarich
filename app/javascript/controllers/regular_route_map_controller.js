import { Controller } from "@hotwired/stimulus"
import { MapInitializer } from "controllers/maps/maplibre/map_initializer"
import * as maplibregl from "maplibre-gl"

const DETOUR_COLOR = "#94A3B8"

/**
 * A static map of one regular route on the Insights page: the usual way as a
 * bold line in the user's track color, the other ways as thin grey lines,
 * and both ends as markers that match the legend dots next to the place
 * names. The map is built only once
 * its slide scrolls into view, so a carousel of routes opens one WebGL
 * context at a time instead of all of them on page load.
 */
export default class extends Controller {
  static values = {
    usual: Array,
    others: Array,
    ends: Array,
    mapStyle: { type: String, default: "light" },
    trackColor: { type: String, default: "#6366F1" },
  }

  connect() {
    this.observer = new IntersectionObserver(
      (entries) => {
        if (entries.some((entry) => entry.isIntersecting)) this.build()
      },
      { threshold: 0.25 },
    )
    this.observer.observe(this.element)
  }

  async build() {
    this.observer?.disconnect()
    this.observer = null
    if (this.map) return

    const map = await MapInitializer.initialize(this.element, {
      mapStyle: this.mapStyleValue,
      showControls: false,
    })
    // The slide may have left the page (a Turbo frame swap) while the style
    // was loading; disconnect() ran before there was a map to remove.
    if (!this.element.isConnected) {
      map.remove()
      return
    }
    this.map = map
    for (const handler of [
      "dragPan",
      "scrollZoom",
      "boxZoom",
      "dragRotate",
      "doubleClickZoom",
      "touchZoomRotate",
      "keyboard",
    ]) {
      this.map[handler].disable()
    }
    this.map.on("load", () => this.draw())
  }

  draw() {
    this.addLines("detours", this.othersValue, {
      "line-color": DETOUR_COLOR,
      "line-width": 2,
      "line-opacity": 0.75,
    })
    this.addLines("usual-casing", [this.usualValue], {
      "line-color": "#FFFFFF",
      "line-width": 7,
      "line-opacity": 0.85,
    })
    this.addLines("usual", [this.usualValue], {
      "line-color": this.trackColorValue,
      "line-width": 4,
    })
    this.addEnds()
    this.fit()
  }

  addLines(id, lines, paint) {
    const coordinates = lines.filter((line) => line?.length > 1)
    if (!coordinates.length) return

    this.map.addSource(id, {
      type: "geojson",
      data: {
        type: "Feature",
        geometry: { type: "MultiLineString", coordinates },
      },
    })
    this.map.addLayer({
      id,
      type: "line",
      source: id,
      layout: { "line-join": "round", "line-cap": "round" },
      paint,
    })
  }

  // The origin is a filled dot, the destination a ring: the same marks the
  // card puts next to the two place names.
  addEnds() {
    if (this.endsValue.length !== 2) return

    this.map.addSource("ends", {
      type: "geojson",
      data: {
        type: "FeatureCollection",
        features: this.endsValue.map((coordinates, index) => ({
          type: "Feature",
          properties: { origin: index === 0 },
          geometry: { type: "Point", coordinates },
        })),
      },
    })
    this.map.addLayer({
      id: "ends",
      type: "circle",
      source: "ends",
      paint: {
        "circle-radius": 6,
        "circle-color": [
          "case",
          ["get", "origin"],
          this.trackColorValue,
          "#FFFFFF",
        ],
        "circle-stroke-color": [
          "case",
          ["get", "origin"],
          "#FFFFFF",
          this.trackColorValue,
        ],
        "circle-stroke-width": 3,
      },
    })
  }

  fit() {
    const bounds = new maplibregl.LngLatBounds()
    for (const line of [this.usualValue, ...this.othersValue]) {
      for (const coordinate of line || []) bounds.extend(coordinate)
    }
    for (const coordinate of this.endsValue) bounds.extend(coordinate)
    if (bounds.isEmpty()) return

    this.map.fitBounds(bounds, { padding: 32, maxZoom: 16, animate: false })
  }

  disconnect() {
    this.observer?.disconnect()
    this.map?.remove()
    this.map = null
  }
}
