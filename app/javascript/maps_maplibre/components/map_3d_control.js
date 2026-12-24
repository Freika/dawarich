import { Toast } from "maps_maplibre/components/toast"
import { Map3DLayer } from "maps_maplibre/layers/map_3d"

// Keep camera mode in the current user's tab across date changes. Opening
// another map or signing in as someone else must not opt into tile requests.
export class Map3DControl {
  constructor(panel, scope) {
    this.panel = panel
    this.select = panel.querySelector("select")
    this.key = scope && `dawarich:map:3d:${scope}`
    // The toolbar should never start external terrain requests by default.
    this.preferred = "buildings"
    this.mode = "off"
  }

  onAdd(map) {
    this.map = map
    this.container = document.createElement("div")
    this.container.className =
      "maplibregl-ctrl maplibregl-ctrl-group flex items-center"
    this.button = document.createElement("button")
    this.button.type = "button"
    this.button.className = "font-bold text-gray-800"
    this.button.dataset.testid = "map-button-3d"
    this.container.append(this.button)

    this.button.addEventListener("click", this.toggle)
    this.select.addEventListener("change", this.changeMode)
    map.on("style.load", this.loadStyle)
    this.basemap = map.getStyle()?.layers

    let initial
    try {
      if (this.key) initial = sessionStorage.getItem(this.key)
    } catch {
      // Storage may be disabled.
    }
    this.select.value = initial || "off"
    this.setMode(this.select.value || "off", false)
    return this.container
  }

  toggle = () => {
    this.setMode(this.mode === "off" ? this.preferred : "off")
  }

  changeMode = () => {
    this.setMode(this.select.value)
  }

  setMode(mode, animate = true) {
    const active = mode !== "off"
    const wasActive = this.mode !== "off"
    this.mode = mode
    if (active) this.preferred = mode
    this.select.value = mode
    const option = this.select.querySelector(
      `option[value="${this.preferred}"]`,
    )
    this.button.textContent = active ? "2D" : "3D"
    this.button.title = `${this.panel.dataset.label} · ${active ? "2D" : option.textContent}`
    this.button.setAttribute("aria-label", this.button.title)

    try {
      if (this.key) sessionStorage.setItem(this.key, mode)
    } catch {
      // The live control works without storage.
    }

    if (active !== wasActive) {
      this.map.easeTo({ pitch: active ? 55 : 0, duration: animate ? 550 : 0 })
    }
    this.render()
  }

  loadStyle = () => {
    this.basemap = this.map.getStyle().layers
    this.render()
  }

  render() {
    this.layer?.remove()
    this.layer = null
    if (this.mode === "off" || !this.basemap || !this.map.getStyle()) return
    this.layer = new Map3DLayer(this.map, this.basemap, this.fallback)
    try {
      this.layer.add(this.mode)
    } catch {
      this.fallback()
    }
  }

  fallback = () => {
    Toast.error(this.panel.dataset.loadError)
    this.setMode(this.mode === "buildings" ? "off" : "buildings")
  }

  onRemove() {
    this.map.off("style.load", this.loadStyle)
    this.button.removeEventListener("click", this.toggle)
    this.select.removeEventListener("change", this.changeMode)
    this.layer?.remove()
    this.container.remove()
  }
}
