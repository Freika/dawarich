import { Controller } from "@hotwired/stimulus"
import Flash from "./flash_controller"

export default class extends Controller {
  static targets = ["scene", "segment", "shareButton", "link", "form"]
  static values = { year: Number, error: String, copied: String }

  connect() {
    this.index = 0
  }

  disconnect() {
    this.abortController?.abort()
    for (const url of this.objectUrls || []) URL.revokeObjectURL(url)
    this.objectUrls = []
  }

  next() {
    this.show(Math.min(this.index + 1, this.sceneTargets.length - 1))
  }

  prev() {
    this.show(Math.max(this.index - 1, 0))
  }

  show(index) {
    this.index = index
    this.sceneTargets.forEach((scene, i) => {
      scene.classList.toggle("hidden", i !== index)
    })
    this.segmentTargets.forEach((segment, i) => {
      segment.classList.toggle("bg-primary", i <= index)
      segment.classList.toggle("bg-base-300", i > index)
    })
  }

  save() {
    this.formTarget.requestSubmit()
  }

  async share({ params: { scene, url } }) {
    const file = await this.fetchCard(url, scene)
    if (!file) return

    if (!navigator.canShare?.({ files: [file] })) {
      this.saveFile(file, scene)
      return
    }

    try {
      await navigator.share({ files: [file] })
      this.track("share", scene)
    } catch (error) {
      if (error.name === "AbortError") return
      if (error.name === "NotAllowedError") {
        this.saveFile(file, scene)
        return
      }
      Flash.show("error", this.errorValue)
    }
  }

  async download({ params: { scene, url } }) {
    const file = await this.fetchCard(url, scene)
    if (file) this.saveFile(file, scene)
  }

  async copyLink() {
    try {
      await navigator.clipboard.writeText(this.linkTarget.value)
      Flash.show("notice", this.copiedValue)
      this.track("copy_link", null)
    } catch (_error) {
      this.linkTarget.select()
    }
  }

  async fetchCard(url, scene) {
    this.abortController?.abort()
    this.abortController = new AbortController()
    this.setBusy(true)

    try {
      const response = await fetch(url, {
        signal: this.abortController.signal,
        credentials: "same-origin",
      })
      if (!response.ok) throw new Error(`HTTP ${response.status}`)

      const blob = await response.blob()
      return new File([blob], this.filename(scene), { type: "image/png" })
    } catch (error) {
      if (error.name !== "AbortError") Flash.show("error", this.errorValue)
      return null
    } finally {
      this.setBusy(false)
    }
  }

  saveFile(file, scene) {
    const url = URL.createObjectURL(file)
    this.objectUrls = [...(this.objectUrls || []), url]

    const link = document.createElement("a")
    link.href = url
    link.download = file.name
    link.click()

    this.track("download", scene)
  }

  setBusy(busy) {
    this.shareButtonTargets.forEach((button) => {
      button.disabled = busy
    })
  }

  filename(scene) {
    return `dawarich-wrapped-${this.yearValue}-${scene}.png`
  }

  track(method, scene) {
    window.posthog?.capture("wrapped_shared", {
      method,
      scene,
      year: this.yearValue,
    })
  }
}
