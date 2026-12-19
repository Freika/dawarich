import { Controller } from "@hotwired/stimulus"
import Flash from "controllers/flash_controller"

export default class extends Controller {
  static targets = [
    "shareButton",
    "link",
    "form",
    "enabled",
    "rotateButton",
    "saveError",
  ]
  static values = { year: Number, error: String, copied: String }

  initialize() {
    this.pendingFields = new Set()
    this.cards = new Map()
    this.prefetches = new Map()
    this.objectUrls = []
  }

  connect() {
    if (this.hasFormTarget)
      this.confirmedExpiration = this.formTarget.elements.expiration?.value
    if (typeof BroadcastChannel === "undefined") return
    this.updates = new BroadcastChannel(`dawarich-wrapped-${this.yearValue}`)
    this.updates.onmessage = () => this.externalUpdate()
  }

  // A card is fetched once its Share row scrolls into view, so a tap on Share
  // finds it ready and navigator.share still runs inside the user gesture.
  shareButtonTargetConnected(button) {
    button.disabled = this.sharingBlocked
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
    this.updates?.close()
    this.updates = null
    this.visibility?.disconnect()
    this.visibility = null
    this.abortPrefetches()
    this.cardRequest?.abort()
    for (const url of this.objectUrls) URL.revokeObjectURL(url)
    this.objectUrls = []
    this.cards.clear()
  }

  // Serialize saves and keep changes made during a request for the next one.
  save(event) {
    if (event && this.reloadRequired) return
    if (event) this.pendingFields.add(event.target.name)
    if (this.saving) {
      this.saveQueued = true
      return
    }
    if (this.hasEnabledTarget)
      this.submittedEnabled = this.enabledTarget.checked
    this.submittedExpiration = this.formTarget.elements?.expiration?.value
    this.submittedFields = this.pendingFields
    this.pendingFields = new Set()
    this.saving = true
    this.clearCards()
    this.setBusy(true)
    this.formTarget.requestSubmit()
  }

  // Untouched switches may be stale in another tab. Keep both the hidden
  // fallback and the checked value for each switch the user actually changed.
  prepareForm({ formData }) {
    for (const name of new Set(formData.keys())) {
      if (name !== "enabled" && !name.startsWith("visibility[")) continue
      if (!this.submittedFields?.has(name)) formData.delete(name)
    }
  }

  get sharingBlocked() {
    return Boolean(
      this.saving || this.rotating || this.saveFailed || this.reloadRequired,
    )
  }

  clearCards() {
    this.abortPrefetches()
    this.cardRequest?.abort()
    this.cards.clear()
  }

  invalidate(event) {
    this.saving = false
    if (event?.detail.fetchResponse?.statusCode === 409)
      return this.externalUpdate()
    this.saveFailed = Boolean(event && event.detail.success !== true)
    if (this.saveFailed) {
      // Only a rejected visibility edit is safe to retry on the next change.
      if (
        event.detail.fetchResponse?.statusCode !== 422 ||
        this.submittedFields.has("enabled") ||
        this.submittedFields.has("expiration")
      )
        return this.unconfirmed()
      for (const name of this.submittedFields) this.pendingFields.add(name)
    } else {
      if (this.hasEnabledTarget && this.submittedFields?.has("enabled"))
        this.enabledTarget.defaultChecked = this.submittedEnabled
      this.confirmedExpiration = this.submittedExpiration
      this.publishUpdate(event)
    }
    if (this.saveQueued) {
      this.saveQueued = false
      this.save()
      return
    }

    if (this.reloadRequired) return this.reloadPage()
    this.setBusy(false)
    this.clearCards()
    if (this.sharingBlocked) return
    for (const button of this.shareButtonTargets)
      this.visibility?.observe(button)
  }

  // Update the form before sending a queued edit. Turbo may apply the
  // returned streams after submit-end.
  publishUpdate(event) {
    const version = event?.detail.fetchResponse?.response?.headers.get(
      "X-Digest-Sharing-Version",
    )
    if (version) this.formTarget.elements.sharing_version.value = version
    this.updates?.postMessage("saved")
  }

  unconfirmed() {
    this.saveFailed = true
    this.clearCards()
    this.setBusy(true)
    if (this.hasEnabledTarget)
      this.enabledTarget.checked = this.enabledTarget.defaultChecked
    if (this.confirmedExpiration)
      this.formTarget.elements.expiration.value = this.confirmedExpiration
    // A concurrent save may have made the entire panel inert. Keep the reload
    // action available, with only the unconfirmed form disabled.
    this.formTarget.inert = true
    this.element.inert = false
    this.saveErrorTarget.hidden = false
  }

  rotateButtonTargetConnected(button) {
    button.disabled = this.sharingBlocked
  }

  rotationStarted() {
    this.rotating = true
    this.formTarget.inert = true
    this.setBusy(true)
  }

  linkRotated(event) {
    this.rotating = false
    if (event.detail.fetchResponse?.statusCode === 409)
      return this.externalUpdate()
    if (event.detail.success !== true) return this.unconfirmed()
    this.formTarget.inert = false
    this.setBusy(false)
    this.publishUpdate(event)
  }

  restore(event) {
    if (event.persisted) this.externalUpdate()
  }

  // The rendered switches, URL and PNGs must all describe the same save.
  // Let any queued edits finish before replacing this tab's stale panel.
  externalUpdate() {
    this.reloadRequired = true
    this.element.inert = true
    this.clearCards()
    this.setBusy(true)
    if (!this.saving) this.reloadPage()
  }

  reloadPage() {
    window.location.reload()
  }

  share({ params: { scene, url } }) {
    if (this.sharingBlocked) return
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
    if (this.sharingBlocked) return
    const file = this.cards.get(scene) || (await this.fetchCard(url, scene))
    if (file) this.saveFile(file, scene)
  }

  async copyLink() {
    if (this.sharingBlocked) return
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
        if (
          error.name === "NotAllowedError" &&
          this.cards.get(scene) === file
        ) {
          this.saveFile(file, scene)
          return
        }
        Flash.show("error", this.errorValue)
      })
  }

  prefetch(scene, url) {
    if (this.sharingBlocked) return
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
    const request = new AbortController()
    this.cardRequest = request
    this.setBusy(true)

    try {
      const pending = this.prefetches.get(scene)
      const file = await (pending?.promise ||
        this.requestCard(url, scene, request.signal))
      if (request.signal.aborted) return null
      this.cards.set(scene, file)
      return file
    } catch (error) {
      if (error.name !== "AbortError") Flash.show("error", this.errorValue)
      return null
    } finally {
      if (this.cardRequest === request) this.setBusy(false)
    }
  }

  async requestCard(url, scene, signal) {
    const response = await fetch(url, { signal, credentials: "same-origin" })
    if (!response.ok) throw new Error(`HTTP ${response.status}`)

    // A session that expired in another tab can redirect to a 200 sign-in page.
    const blob = await response.blob()
    if (blob.type !== "image/png") throw new Error("Expected a PNG card")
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
    this.rotateButtonTargets.forEach((button) => {
      button.disabled = this.sharingBlocked
    })
    this.shareButtonTargets.forEach((button) => {
      button.disabled = busy || this.sharingBlocked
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
