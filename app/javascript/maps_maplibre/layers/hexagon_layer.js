import { translate } from "i18n"
import * as maplibregl from "maplibre-gl"
import { VectorTileLayer } from "maps_maplibre/layers/base_layer"

export class HexagonLayer extends VectorTileLayer {
  constructor(map, options = {}) {
    super(map, { id: "hexagons", ...options })
    this.tileKind = "hexagons"
    this.hoveredId = null
    this.popup = new maplibregl.Popup({
      closeButton: false,
      closeOnClick: false,
      offset: 8,
    })
    this._mousemoveHandler = (event) => this._onMouseMove(event)
    this._mouseleaveHandler = () => this._clearHover()
  }

  getSourceConfig() {
    return {
      ...super.getSourceConfig(),
      maxzoom: 14,
      promoteId: { hexagons: "h3_index" },
    }
  }

  add(data, beforeId = null) {
    super.add(data, beforeId)
    this.map.on("mousemove", "hexagons-fill", this._mousemoveHandler)
    this.map.on("mouseleave", "hexagons-fill", this._mouseleaveHandler)
    this.map.on("zoomstart", this._mouseleaveHandler)
  }

  remove() {
    this._clearHover()
    this.map.off("mousemove", "hexagons-fill", this._mousemoveHandler)
    this.map.off("mouseleave", "hexagons-fill", this._mouseleaveHandler)
    this.map.off("zoomstart", this._mouseleaveHandler)
    super.remove()
  }

  hide() {
    this._clearHover()
    super.hide()
  }

  retry() {
    this._tileErrorReported = false
    this.refresh()
  }

  refresh() {
    this._clearHover()
    super.refresh()
  }

  _setHover(id, hover) {
    if (id == null || !this.map.getSource(this.sourceId)) return
    this.map.setFeatureState(
      { source: this.sourceId, sourceLayer: "hexagons", id },
      { hover },
    )
  }

  _clearHover() {
    if (this.hoveredId == null) return
    this._setHover(this.hoveredId, false)
    this.hoveredId = null
    this.map.getCanvas().style.cursor = ""
    this.popup.remove()
  }

  _onMouseMove(event) {
    const feature = event.features?.[0]
    if (!this.visible || feature?.id == null) return
    if (this.hoveredId !== feature.id) {
      this._setHover(this.hoveredId, false)
      this.hoveredId = feature.id
      this._setHover(feature.id, true)
    }
    this.map.getCanvas().style.cursor = "pointer"
    const count = Number(feature.properties.count).toLocaleString()
    this.popup
      .setLngLat(event.lngLat)
      .setHTML(translate("hexagons.points", { count }))
      .addTo(this.map)
  }

  getLayerConfigs() {
    return [
      {
        id: "hexagons-fill",
        type: "fill",
        source: this.sourceId,
        "source-layer": "hexagons",
        paint: {
          "fill-color": [
            "interpolate",
            ["linear"],
            ["get", "log_count"],
            0,
            "#1E3A8A",
            1,
            "#3B82F6",
            2,
            "#06B6D4",
            3,
            "#0D9488",
            4,
            "#F59E0B",
          ],
          "fill-opacity": 0.6,
        },
      },
      {
        id: "hexagons-outline",
        type: "line",
        source: this.sourceId,
        "source-layer": "hexagons",
        paint: {
          "line-color": [
            "case",
            ["boolean", ["feature-state", "hover"], false],
            "rgba(255,255,255,0.95)",
            "rgba(255,255,255,0.35)",
          ],
          "line-width": [
            "case",
            ["boolean", ["feature-state", "hover"], false],
            2,
            1,
          ],
        },
      },
    ]
  }
}
