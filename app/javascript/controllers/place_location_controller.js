import { Controller } from "@hotwired/stimulus"
import { MapInitializer } from "controllers/maps/maplibre/map_initializer"
import * as maplibregl from "maplibre-gl"

export default class extends Controller {
  static targets = ["map", "latitude", "longitude", "coordinates"]
  static values = {
    latitude: Number,
    longitude: Number,
    editable: Boolean,
    tilesUrl: String,
    tilesFallback: Boolean,
  }

  async connect() {
    this.disposed = false
    // 0,0 means no spot yet (a new Home): show the world and no pin, rather
    // than a pin on the empty ocean off West Africa.
    const hasSpot = Boolean(this.latitudeValue || this.longitudeValue)
    const center = [this.longitudeValue, this.latitudeValue]
    const map = await MapInitializer.initialize(this.mapTarget, {
      center: hasSpot ? center : [0, 20],
      zoom: hasSpot ? 14 : 1,
      vectorTilesUrl: this.tilesUrlValue || null,
      tilesFallback: this.tilesFallbackValue,
    })
    if (this.disposed) {
      map.remove()
      return
    }
    this.map = map
    if (hasSpot) this.placeMarker(center)
    if (this.editableValue) {
      map.on("click", (event) => this.setCoordinates(event.lngLat))
    }
    // Fields filled while the map was loading (e.g. an early geolocation answer).
    if (
      this.hasLatitudeTarget &&
      this.latitudeTarget.value &&
      this.longitudeTarget.value
    ) {
      this.coordinatesChanged()
    }
  }

  setCoordinates({ lat, lng }) {
    this.latitudeTarget.value = lat.toFixed(6)
    this.longitudeTarget.value = lng.toFixed(6)
    this.placeMarker([lng, lat])
    this.showCoordinates(lat, lng)
    for (const field of [this.latitudeTarget, this.longitudeTarget]) {
      field.dispatchEvent(new Event("input", { bubbles: true }))
    }
  }

  coordinatesChanged() {
    if (!this.map) return
    const lat = Number(this.latitudeTarget.value)
    const lng = Number(this.longitudeTarget.value)
    if (
      !Number.isFinite(lat) ||
      !Number.isFinite(lng) ||
      Math.abs(lat) > 90 ||
      Math.abs(lng) > 180
    )
      return
    this.placeMarker([lng, lat])
    this.showCoordinates(lat, lng)
    this.map.easeTo({ center: [lng, lat], zoom: 14 })
  }

  placeMarker(lngLat) {
    if (this.marker) {
      this.marker.setLngLat(lngLat)
      return
    }
    this.marker = new maplibregl.Marker({ draggable: this.editableValue })
      .setLngLat(lngLat)
      .addTo(this.map)
    if (this.editableValue) {
      this.marker.on("dragend", () =>
        this.setCoordinates(this.marker.getLngLat()),
      )
    }
  }

  showCoordinates(lat, lng) {
    if (!this.hasCoordinatesTarget) return
    this.coordinatesTarget.textContent = `${lat.toFixed(5)}, ${lng.toFixed(5)}`
  }

  disconnect() {
    this.disposed = true
    this.marker?.remove()
    this.map?.remove()
  }
}
