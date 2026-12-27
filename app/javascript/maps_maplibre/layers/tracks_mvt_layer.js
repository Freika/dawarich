import { VectorTileLayer } from "maps_maplibre/layers/base_layer"

/**
 * Vector-tile line layer for canonical backend Tracks.
 */
export class TracksMvtLayer extends VectorTileLayer {
  constructor(map, options = {}) {
    const tracksEnabled = options.tracksEnabled === true
    super(map, {
      id: "tracks-mvt",
      ...options,
      visible: tracksEnabled,
    })
    this.tileKind = "tracks"
    this.excludedFeatureId = null
    this.polarId = `${this.id}-polar`
    this.syncPolar = () => this._syncPolar()
    this.flightBounds = ["start_timestamp", "end_timestamp"]
    this.tracksEnabled = tracksEnabled
    this.trackColor = options.trackColor || "#6366F1"
    this.speedColoring = options.speedColoring === true
    this.speedColorScale = options.speedColorScale
    this.onEmptyTracks = options.onEmptyTracks || null
    this._sourceDataHandler = null
    this._emptyTracksReported = false
  }

  setSelectedTrackId(id) {
    const next = id == null ? null : Number(id)
    if (this.excludedFeatureId === next) return

    this.excludedFeatureId = next
    this._applyTileFilter()
  }

  add(data, beforeId = null) {
    super.add(data, beforeId)
    this._emptyTracksReported = false
    this._watchEmptyTracks()
    this.map.on("moveend", this.syncPolar)
    this.map.on("projectiontransition", this.syncPolar)
  }

  remove() {
    this.map.off("moveend", this.syncPolar)
    this.map.off("projectiontransition", this.syncPolar)
    this._unwatchEmptyTracks()
    this._removePolar()
    super.remove()
  }

  getSourceIds() {
    return this.map.getSource(this.polarId)
      ? [this.sourceId, this.polarId]
      : [this.sourceId]
  }

  getLayerIds() {
    return this.map.getLayer(this.polarId) ? [this.id, this.polarId] : [this.id]
  }

  setVisibility(visible) {
    super.setVisibility(visible)
    this._syncPolar(visible)
  }

  _syncPolar(visible = this.visible) {
    if (!visible || this.map.getProjection?.()?.type !== "globe")
      return this._removePolar()

    const bounds = this.map.getBounds()
    if (bounds.getNorth() < 85 && bounds.getSouth() > -85)
      return this._removePolar()
    if (!this.map.getLayer(this.id) || this.map.getLayer(this.polarId)) return

    const separator = this._tileUrl.includes("?") ? "&" : "?"
    if (!this.map.getSource(this.polarId)) {
      this.map.addSource(this.polarId, {
        type: "vector",
        tiles: [`${this._tileUrl}${separator}polar=true`],
        maxzoom: 0,
      })
    }
    const filter = this.map.getFilter?.(this.id)
    const config = this.getLayerConfigs()[0]
    config.paint["line-opacity"] =
      this.map.getPaintProperty?.(this.id, "line-opacity") ?? 1
    this.map.addLayer(
      {
        ...config,
        id: this.polarId,
        source: this.polarId,
        ...(filter && { filter }),
      },
      this.id,
    )
  }

  _removePolar() {
    if (this.map.getLayer(this.polarId)) this.map.removeLayer(this.polarId)
    if (this.map.getSource(this.polarId)) this.map.removeSource(this.polarId)
  }

  refresh() {
    super.refresh()
    if (this.map.getSource(this.polarId)) this.map.refreshTiles?.(this.polarId)
  }

  _watchEmptyTracks() {
    if (this._sourceDataHandler || !this.onEmptyTracks) return

    this._sourceDataHandler = (event) => {
      if (
        !event?.isSourceLoaded ||
        this._emptyTracksReported ||
        !this.tracksEnabled
      )
        return
      const sources = this.getSourceIds()
      if (!sources.includes(event.sourceId)) return
      if (sources.some((id) => this.map.isSourceLoaded?.(id) === false)) return

      const hasTracks = sources.some(
        (id) =>
          this.map.querySourceFeatures?.(id, { sourceLayer: "tracks" })?.length,
      )
      if (hasTracks) {
        this._unwatchEmptyTracks()
        return
      }

      this._emptyTracksReported = true
      this.onEmptyTracks()
    }
    this.map.on("sourcedata", this._sourceDataHandler)
  }

  _unwatchEmptyTracks() {
    if (!this._sourceDataHandler) return

    this.map.off("sourcedata", this._sourceDataHandler)
    this._sourceDataHandler = null
  }

  getLayerConfigs() {
    return [
      {
        id: this.id,
        type: "line",
        source: this.sourceId,
        "source-layer": "tracks",
        layout: {
          "line-join": "round",
          "line-cap": "round",
        },
        paint: {
          "line-color": this._lineColor(),
          "line-width": 3,
          "line-opacity": 1,
        },
      },
    ]
  }

  setEnabled(enabled) {
    this.tracksEnabled = enabled === true
    this.toggle(this.tracksEnabled)
  }

  setColors({ trackColor } = {}) {
    if (trackColor) this.trackColor = trackColor
    this._repaint()
  }

  _repaint() {
    for (const id of this.getLayerIds()) {
      if (this.map.getLayer(id))
        this.map.setPaintProperty(id, "line-color", this._lineColor())
    }
  }

  _lineColor() {
    if (!this.speedColoring) return this.trackColor

    const defaults = "0:#00ff00|15:#00ffff|30:#ff00ff|50:#ffff00|100:#ff3300"
    const parse = (scale) => {
      const stops = new Map()
      for (const segment of String(scale).split("|")) {
        const [speed, color, extra] = segment.split(":")
        const value = Number(speed)
        if (
          !speed?.trim() ||
          !Number.isFinite(value) ||
          value < 0 ||
          !/^#[0-9a-f]{6}$/i.test(color) ||
          extra !== undefined
        )
          return []
        stops.set(value, color)
      }
      return [...stops].sort(([a], [b]) => a - b)
    }
    let stops = parse(this.speedColorScale)
    if (stops.length < 2) stops = parse(defaults)
    return [
      "interpolate",
      ["linear"],
      [
        "to-number",
        ["coalesce", ["get", "segment_speed"], ["get", "avg_speed"]],
        0,
      ],
      ...stops.flatMap(([speed, color]) => [speed, ["to-color", color]]),
    ]
  }

  setSpeedColoring({ enabled, scale } = {}) {
    const changed = this.speedColoring !== (enabled === true)
    this.speedColoring = enabled === true
    this.speedColorScale = scale
    if (!changed) {
      this._repaint()
      return
    }

    this._rebuild({ startAt: this.startAt, endAt: this.endAt })
  }

  _appendTileParams(params) {
    if (this.speedColoring) params.set("speed_coloring", "true")
  }
}
