import { Controller } from "@hotwired/stimulus"
import Flash from "controllers/flash_controller"

export default class extends Controller {
  static targets = ["shareButton", "link", "form"]
  static values = { year: Number, error: String, copied: String }

  initialize() {
    this.cards = new Map()
    this.prefetches = new Map()
    this.objectUrls = []
  }

  // A card is fetched once its Share row scrolls into view, so a tap on Share
  // finds it ready and navigator.share still runs inside the user gesture.
  shareButtonTargetConnected(button) {
    this.visibility ||= new IntersectionObserver((entries) => {
      for (const { target, isIntersecting } of entries) {
        if (!isIntersecting) continue
        this.visibility.unobserve(target)
        this.prefetch(
          target.dataset.wrappedSceneParam,
          target.dataset.wrappedUrlParam,
        )
      }
    })
    this.visibility.observe(button)
  }

  shareButtonTargetDisconnected(button) {
    this.visibility?.unobserve(button)
  }

  disconnect() {
    this.visibility?.disconnect()
    this.visibility = null
    this.abortPrefetches()
    this.cardRequest?.abort()
    for (const url of this.objectUrls) URL.revokeObjectURL(url)
    this.objectUrls = []
    this.cards.clear()
  }

  // One save at a time: each submit carries the whole form, so a later save must
  // not race an earlier one and land first.
  save() {
    if (this.saving) {
      this.saveQueued = true
      return
    }
    this.saving = true
    this.formTarget.requestSubmit()
  }

  invalidate() {
    this.saving = false
    this.abortPrefetches()
    this.cardRequest?.abort()
    this.cards.clear()
    for (const button of this.shareButtonTargets)
      this.visibility?.observe(button)
    if (this.saveQueued) {
      this.saveQueued = false
      this.save()
    }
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

  prefetch(scene, url) {
    if (this.cards.has(scene) || this.prefetches.has(scene)) return

    const request = new AbortController()
    const promise = this.requestCard(url, scene, request.signal).then(
      (file) => {
        if (this.prefetches.get(scene)?.request === request)
          this.cards.set(scene, file)
        return file
      },
    )
    promise
      .catch(() => {})
      .finally(() => {
        if (this.prefetches.get(scene)?.request === request)
          this.prefetches.delete(scene)
      })
    this.prefetches.set(scene, { request, promise })
  }

  abortPrefetches() {
    for (const { request } of this.prefetches.values()) request.abort()
    this.prefetches.clear()
  }

  async fetchCard(url, scene) {
    this.cardRequest?.abort()
    this.cardRequest = new AbortController()
    this.setBusy(true)

    try {
      const pending = this.prefetches.get(scene)
      if (pending) return await pending.promise

      const file = await this.requestCard(url, scene, this.cardRequest.signal)
      this.cards.set(scene, file)
      return file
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
