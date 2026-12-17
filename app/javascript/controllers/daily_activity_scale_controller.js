import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  connect() {
    this.element.disabled = false
  }

  // Chartkick recreates the linear chart when Turbo restores a snapshot.
  reset() {
    this.element.checked = false
    this.element.disabled = true
  }

  change() {
    const id = this.element.getAttribute("aria-controls")
    const chart = window.Chartkick?.charts[id]?.getChartObject()
    if (!chart) {
      this.element.checked = false
      return
    }

    const axis = chart.options.scales.y
    axis.type = this.element.checked ? "logarithmic" : "linear"
    // Distances are rounded to whole units. Keep a one-unit bar above the baseline.
    axis.min = this.element.checked ? 0.1 : 0
    chart.update("none")
  }
}
