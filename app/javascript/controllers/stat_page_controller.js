import BaseController from "controllers/base_controller"
import { translate } from "i18n"
import * as maplibregl from "maplibre-gl"
import { isAbortedRequest } from "maps_maplibre/layers/base_layer"
import { PointsMvtLayer } from "maps_maplibre/layers/points_mvt_layer"
import { collapsedAttributionControl } from "maps_maplibre/utils/collapsed_attribution"
import {
  finishMapLoadingOn,
  startMapLoading,
} from "maps_maplibre/utils/map_loading"
import { getCurrentTheme } from "maps_maplibre/utils/popup_theme"
import { getMapStyle } from "maps_maplibre/utils/style_manager"

const HEATMAP_PAINT = {
  // Monthly density counts recordings, including markers merged at low zoom.
  "heatmap-weight": ["*", 0.5, ["coalesce", ["get", "count"], 1]],
  "heatmap-intensity": ["interpolate", ["linear"], ["zoom"], 0, 1, 15, 1.5],
  "heatmap-color": [
    "interpolate",
    ["linear"],
    ["heatmap-density"],
    0,
    "rgba(0,0,255,0)",
    0.4,
    "rgb(0,0,255)",
    0.6,
    "rgb(0,255,255)",
    0.7,
    "rgb(0,255,0)",
    0.8,
    "rgb(255,255,0)",
    1,
    "rgb(255,0,0)",
  ],
  "heatmap-radius": [
    "interpolate",
    ["exponential", 1.5],
    ["zoom"],
    10,
    8,
    13,
    15,
    15,
    25,
  ],
  "heatmap-opacity": 0.8,
}

export default class extends BaseController {
  static targets = ["map", "loading", "heatmapBtn", "pointsBtn"]

  connect() {
    super.connect?.()
    this.request = new AbortController()

    this.year = Number.parseInt(
      this.element.dataset.year || `${new Date().getFullYear()}`,
      10,
    )
    this.month = Number.parseInt(
      this.element.dataset.month || `${new Date().getMonth() + 1}`,
      10,
    )
    this.initializeMap(this.request.signal)
  }

  disconnect() {
    this.request?.abort()
    if (this.map) {
      this.map.remove()
      this.map = null
    }
  }

  async initializeMap(signal) {
    try {
      startMapLoading(this.mapTarget)
      const style = await getMapStyle(getCurrentTheme(), {
        vectorTilesUrl: this.element.dataset.tilesUrl || null,
        tilesFallback: this.element.dataset.tilesFallback === "true",
      })
      if (signal.aborted) return

      this.map = new maplibregl.Map({
        container: this.mapTarget,
        style,
        center: [13.404954, 52.520008],
        zoom: 10,
        attributionControl: false,
      })
      finishMapLoadingOn(this.map)
      this.map.addControl(
        new maplibregl.NavigationControl({ showCompass: false }),
        "top-right",
      )
      this.map.addControl(collapsedAttributionControl())
      this.map.addControl(
        new maplibregl.ScaleControl({ maxWidth: 100 }),
        "bottom-right",
      )
      this.map.once("load", () => this.loadMonthData(signal))
    } catch (error) {
      if (signal.aborted) return
      console.error("Error initializing map:", error)
      this.showError(translate("stats.map_initialization_failed"))
    }
  }

  async loadMonthData(signal) {
    if (signal.aborted) return
    this.messageShown = false
    this.showLoading(true)
    const month = `${this.year}-${String(this.month).padStart(2, "0")}`
    const lastDay = new Date(Date.UTC(this.year, this.month, 0)).getUTCDate()
    // Both endpoints parse offset-free times in the signed-in user's zone.
    const startAt = `${month}-01T00:00:00`
    const endAt = `${month}-${lastDay}T23:59:59`
    const params = new URLSearchParams({
      start_date: startAt,
      end_date: endAt,
      mask_privacy_zones: "true",
    })
    try {
      const response = await fetch(`/api/v1/maps/hexagons/bounds?${params}`, {
        signal,
      })
      if (signal.aborted) return
      if (response.status === 404) return this.showNoData()
      if (!response.ok) throw new Error(`HTTP ${response.status}`)
      const bounds = await response.json()
      if (signal.aborted) return
      this.renderLayers(startAt, endAt, bounds)
    } catch (error) {
      if (signal.aborted) return
      console.error("Error loading month data:", error)
      this.showError(translate("stats.location_data_load_failed"))
    } finally {
      if (!signal.aborted && !this.messageShown) this.showLoading(false)
    }
  }

  renderLayers(startAt, endAt, bounds) {
    const { cacheScope, privacyFingerprint } = this.element.dataset
    const points = new PointsMvtLayer(this.map, { cacheScope, startAt, endAt })
    const source = points.getSourceConfig()
    const mask = new URLSearchParams({
      mask_privacy_zones: "true",
      pz: privacyFingerprint || "",
    })
    source.tiles = source.tiles.map((url) => `${url}&${mask}`)
    this.map.on("error", (event) => {
      if (
        event.sourceId === "stat-points" &&
        !isAbortedRequest(event.error) &&
        !this.messageShown
      ) {
        this.showError(translate("stats.location_data_load_failed"))
      }
    })
    this.map.fitBounds(
      [
        [bounds.min_lng, bounds.min_lat],
        [bounds.max_lng, bounds.max_lat],
      ],
      { padding: 40, maxZoom: 14, duration: 0 },
    )
    this.map.addSource("stat-points", source)
    this.map.addLayer({
      id: "stat-heatmap",
      "source-layer": "points",
      type: "heatmap",
      source: "stat-points",
      paint: HEATMAP_PAINT,
    })
    this.map.addLayer({
      id: "stat-circles",
      "source-layer": "points",
      type: "circle",
      source: "stat-points",
      layout: { visibility: "none" },
      paint: {
        "circle-radius": 3,
        "circle-color": "#570df8",
        "circle-opacity": 0.6,
        "circle-stroke-width": 1,
        "circle-stroke-color": "#570df8",
        "circle-stroke-opacity": 0.8,
      },
    })

    this.heatmapBtnTarget.classList.add("btn-active")
    this.pointsBtnTarget.classList.remove("btn-active")
  }

  layerVisible(id) {
    return this.map.getLayoutProperty(id, "visibility") !== "none"
  }

  setLayerVisible(id, visible) {
    this.map.setLayoutProperty(id, "visibility", visible ? "visible" : "none")
  }

  toggleHeatmap() {
    if (!this.map?.getLayer("stat-heatmap")) return

    if (this.layerVisible("stat-heatmap")) {
      this.setLayerVisible("stat-heatmap", false)
      this.heatmapBtnTarget.classList.remove("btn-active")
      this.setLayerVisible("stat-circles", true)
      this.pointsBtnTarget.classList.add("btn-active")
    } else {
      this.setLayerVisible("stat-heatmap", true)
      this.heatmapBtnTarget.classList.add("btn-active")
      this.setLayerVisible("stat-circles", false)
      this.pointsBtnTarget.classList.remove("btn-active")
    }
  }

  togglePoints() {
    if (!this.map?.getLayer("stat-circles")) return

    if (this.layerVisible("stat-circles")) {
      this.setLayerVisible("stat-circles", false)
      this.pointsBtnTarget.classList.remove("btn-active")
    } else {
      this.setLayerVisible("stat-circles", true)
      this.pointsBtnTarget.classList.add("btn-active")
      this.setLayerVisible("stat-heatmap", false)
      this.heatmapBtnTarget.classList.remove("btn-active")
    }
  }

  showLoading(show) {
    if (this.hasLoadingTarget) {
      this.loadingTarget.style.display = show ? "flex" : "none"
    }
  }

  showError(message) {
    if (!this.hasLoadingTarget) return

    this.messageShown = true
    const container = document.createElement("div")
    container.className = "alert alert-error"
    const span = document.createElement("span")
    span.textContent = message
    container.appendChild(span)
    this.loadingTarget.replaceChildren(container)
    this.loadingTarget.style.display = "flex"
  }

  showNoData() {
    if (!this.hasLoadingTarget) return

    this.messageShown = true
    const dateLabel = new Date(this.year, this.month - 1).toLocaleDateString(
      document.documentElement.lang || undefined,
      { month: "long", year: "numeric" },
    )
    const container = document.createElement("div")
    container.className = "alert alert-info"
    const span = document.createElement("span")
    span.textContent = translate("stats.no_location_data", { date: dateLabel })
    container.appendChild(span)
    this.loadingTarget.replaceChildren(container)
    this.loadingTarget.style.display = "flex"
  }
}
