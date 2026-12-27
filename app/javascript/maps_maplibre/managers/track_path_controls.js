/** Keeps the route selector honest while a different geometry is loading. */
export class TrackPathControls {
  constructor(element) {
    this.element = element
  }

  render(mode, color) {
    this.element.dataset.currentMode = mode
    if (color) this.element.style.setProperty("--track-path-color", color)
    for (const button of this.element.querySelectorAll("button[data-mode]")) {
      button.setAttribute("aria-pressed", String(button.dataset.mode === mode))
    }
    for (const hint of this.element.querySelectorAll("[data-route-hint]")) {
      hint.hidden = hint.dataset.routeHint !== mode
    }
  }

  async switchTo(mode, apply) {
    if (this.element.getAttribute("aria-busy") === "true") return false

    const error = this.element.querySelector("[data-route-error]")
    error.hidden = true
    this.setBusy(true)
    try {
      const feature = await apply()
      if (!feature) throw new Error("Route was not displayed")
      this.render(mode, feature.properties?.color)
      return true
    } catch {
      error.hidden = false
      return false
    } finally {
      this.setBusy(false)
    }
  }

  setBusy(busy) {
    this.element.setAttribute("aria-busy", String(busy))
    for (const button of this.element.querySelectorAll("button[data-mode]")) {
      button.disabled = busy
    }
    this.element.querySelector("[data-route-loading]").hidden = !busy
    this.element.querySelector("[data-route-hints]").hidden = busy
  }
}
