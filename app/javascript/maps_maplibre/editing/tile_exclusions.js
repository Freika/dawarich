const TRACK_LAYERS = ["tracks-mvt", "tracks-mvt-polar"]

// Range changes replace MapLibre sources and discard their filters, and flight
// toggles swap the base filter. apply() re-captures the current base filter
// (unless it is still the one this instance set) and puts the focused edit
// exclusions back on top.
export class TileExclusions {
  constructor(map) {
    this.map = map
    this.active = false
  }

  apply({ trackId, pointIds }) {
    this.previousTrackFilter = this._base(
      "tracks-mvt",
      this.appliedTrackFilter,
      this.previousTrackFilter,
    )
    this.previousPointFilter = this._base(
      "points-mvt",
      this.appliedPointFilter,
      this.previousPointFilter,
    )
    this.active = true
    this.appliedTrackFilter = null
    this.appliedPointFilter = null
    if (trackId && this.map.getLayer("tracks-mvt")) {
      this.appliedTrackFilter = this._combine(this.previousTrackFilter, [
        "!=",
        ["get", "id"],
        trackId,
      ])
      this._filterTracks(this.appliedTrackFilter)
    }
    if (this.map.getLayer("points-mvt")) {
      this.appliedPointFilter = this._combine(this.previousPointFilter, [
        "!",
        ["in", ["get", "id"], ["literal", pointIds]],
      ])
      this.map.setFilter("points-mvt", this.appliedPointFilter)
    }
  }

  restore() {
    if (!this.active) return
    // Selection, flight or range changes may already have replaced our filter.
    for (const id of TRACK_LAYERS) {
      this._restore(id, this.appliedTrackFilter, this.previousTrackFilter)
    }
    this._restore(
      "points-mvt",
      this.appliedPointFilter,
      this.previousPointFilter,
    )
    this.active = false
  }

  _restore(layerId, applied, previous) {
    if (!applied || !this.map.getLayer(layerId)) return
    if (this.map.getFilter && !this._owns(layerId, applied)) return
    this.map.setFilter(layerId, previous)
  }

  _owns(layerId, applied) {
    return (
      JSON.stringify(this.map.getFilter(layerId)) === JSON.stringify(applied)
    )
  }

  _filterTracks(filter) {
    for (const id of TRACK_LAYERS) {
      if (this.map.getLayer(id)) this.map.setFilter(id, filter)
    }
  }

  _base(layerId, applied, previous) {
    if (
      this.active &&
      applied &&
      this.map.getFilter &&
      this._owns(layerId, applied)
    )
      return previous
    return this.map.getFilter?.(layerId) || null
  }

  _combine(base, exclusion) {
    return base ? ["all", base, exclusion] : exclusion
  }
}
