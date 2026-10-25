import { Controller } from "@hotwired/stimulus"
import Flash from "./flash_controller"

const TYPING_TARGETS = "input, textarea, select, [contenteditable='true']"

export default class extends Controller {
  static targets = ["scene", "segment", "shareButton", "link", "form"]
  static values = { year: Number, error: String, copied: String }

  initialize() {
    this.index = 0
    this.cards = new Map()
    this.prefetches = new Map()
    this.objectUrls = []
  }

  shareButtonTargetConnected() {
    this.prefetchCurrent()
  }

  disconnect() {
    this.abortPrefetches()
    this.cardRequest?.abort()
    for (const url of this.objectUrls) URL.revokeObjectURL(url)
    this.objectUrls = []
    this.cards.clear()
  }

  next(event) {
    if (this.typing(event)) return
    this.show(Math.min(this.index + 1, this.sceneTargets.length - 1))
  }

  prev(event) {
    if (this.typing(event)) return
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
    this.prefetchCurrent()
  }

  save() {
    this.formTarget.requestSubmit()
  }

  invalidate() {
    this.abortPrefetches()
    this.cards.clear()
    this.prefetchCurrent()
  }

  share({ params: { scene, url } }) {
    const file = this.cards.get(scene)
    if (file) {
      this.shareFile(file, scene)
      return
    }

    return this.fetchCard(url, scene).then((fetched) => {
      if (fetched) this.shareFile(fetched, scene)
    })
  }

  async download({ params: { scene, url } }) {
    const file = this.cards.get(scene) || (await this.fetchCard(url, scene))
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

  shareFile(file, scene) {
    if (!navigator.canShare?.({ files: [file] })) {
      this.saveFile(file, scene)
      return
    }

    navigator
      .share({ files: [file] })
      .then(() => this.track("web_share", scene))
      .catch((error) => {
        if (error.name === "AbortError") return
        if (error.name === "NotAllowedError") {
          this.saveFile(file, scene)
          return
        }
        Flash.show("error", this.errorValue)
      })
  }

  prefetchCurrent() {
    const button = this.sceneTargets[this.index]?.querySelector(
      "[data-wrapped-url-param]",
    )
    if (!button) return

    const { wrappedSceneParam: scene, wrappedUrlParam: url } = button.dataset
    if (this.cards.has(scene) || this.prefetches.has(scene)) return

    const request = new AbortController()
    this.prefetches.set(scene, request)
    this.requestCard(url, scene, request.signal)
      .then((file) => {
        if (this.prefetches.get(scene) === request) this.cards.set(scene, file)
      })
      .catch(() => {})
      .finally(() => {
        if (this.prefetches.get(scene) === request)
          this.prefetches.delete(scene)
      })
  }

  abortPrefetches() {
    for (const request of this.prefetches.values()) request.abort()
    this.prefetches.clear()
  }

  async fetchCard(url, scene) {
    this.cardRequest?.abort()
    this.cardRequest = new AbortController()
    this.setBusy(true)

    try {
      return await this.requestCard(url, scene, this.cardRequest.signal)
    } catch (error) {
      if (error.name !== "AbortError") Flash.show("error", this.errorValue)
      return null
    } finally {
      this.setBusy(false)
    }
  }

  async requestCard(url, scene, signal) {
    const response = await fetch(url, { signal, credentials: "same-origin" })
    if (!response.ok) throw new Error(`HTTP ${response.status}`)

    const blob = await response.blob()
    return new File([blob], this.filename(scene), { type: "image/png" })
  }

  saveFile(file, scene) {
    const url = URL.createObjectURL(file)
    this.objectUrls.push(url)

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

  typing(event) {
    return event?.type === "keydown" && event.target.matches?.(TYPING_TARGETS)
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
