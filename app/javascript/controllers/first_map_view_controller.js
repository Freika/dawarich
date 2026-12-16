import { Controller } from "@hotwired/stimulus"
import { queueAnalyticsEvent } from "services/analytics_event"

// Asks the server whether the period the map just loaded holds the points of
// an upload not yet seen on the map, and sends first_map_data_viewed to
// Rybbit from this browser session for each upload it recorded. Rendered only
// while an upload is waiting to be seen.
export default class extends Controller {
  static values = { url: String }

  // A period that loads while a request is in flight waits as pendingPeriod;
  // only the latest one is checked.
  async check(event) {
    this.pendingPeriod = event.detail
    if (this.checking) return
    this.checking = true

    while (this.pendingPeriod) {
      const detail = this.pendingPeriod
      this.pendingPeriod = null
      const period = `${detail.startDate}/${detail.endDate}`
      if (period !== this.checkedPeriod) await this.checkPeriod(detail, period)
    }
    this.checking = false
  }

  async checkPeriod({ startDate, endDate }, period) {
    try {
      const response = await fetch(this.urlValue, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Accept: "application/json",
          "X-CSRF-Token":
            document.querySelector('meta[name="csrf-token"]')?.content || "",
        },
        body: JSON.stringify({ start_at: startDate, end_at: endDate }),
      })
      if (!response.ok) return

      const { recorded = [], pending } = await response.json()
      this.checkedPeriod = period
      for (const uploadId of recorded) {
        queueAnalyticsEvent("first_map_data_viewed", { upload_id: uploadId })
      }
      if (!pending) {
        this.pendingPeriod = null
        this.element.remove()
      }
    } catch (error) {
      console.warn("[FirstMapView] Check failed:", error)
    }
  }
}
