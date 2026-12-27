const REQUESTED_GEOMETRY = {
  original: "original",
  matched: "display",
  compare: "compare",
}

/** Redraws the selected Track as Original, Matched, or both for comparison. */
export class TrackGeometryMode {
  constructor({ api, getTracksLayer, getRange = () => ({}) }) {
    this.api = api
    this.getTracksLayer = getTracksLayer
    this.getRange = getRange
    this.requestVersion = 0
  }

  async apply(trackId, mode, isCurrent = () => true) {
    const layer = this.getTracksLayer()
    if (!layer || layer.speedColoring) return
    const selection = layer.selectedFeature
    const revision = layer.selectionRevision
    const preserveSegments =
      String(selection?.properties?.id) === String(trackId)
    const version = ++this.requestVersion
    const feature = await this.api.fetchTrackWithSegments(trackId, {
      ...this.getRange(),
      geometry: REQUESTED_GEOMETRY[mode] ?? "display",
    })
    if (version !== this.requestVersion || !feature) return
    if (
      mode !== "original" &&
      feature.properties?.map_matching_available === false
    )
      return

    // A card can remain open while another track is active. Only discard
    // the response if the selection changed *after* this click.
    if (
      !isCurrent() ||
      layer !== this.getTracksLayer() ||
      layer.selectedFeature !== selection ||
      layer.selectionRevision !== revision ||
      layer.speedColoring ||
      String(feature.properties?.id) !== String(trackId)
    )
      return

    const matched = feature.properties?.matched_geometry
    if (mode === "compare" && !matched) return
    if (mode === "compare") {
      layer.setSelectedTrack(
        { ...feature, geometry: matched },
        { preserveSegments, compareGeometry: feature.geometry },
      )
    } else {
      layer.setSelectedTrack(feature, { preserveSegments })
    }
    return feature
  }
}
