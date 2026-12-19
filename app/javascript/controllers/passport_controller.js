import { Controller } from "@hotwired/stimulus"
import { RESTING_SPECTRUM, spectrumMotion } from "achievements/spectrum_motion"

const STAMP_STAGGER = 140
const COUNT_DURATION = 1100
const NARROW = "(max-width: 640px)"
const FOIL_MOTION =
  "(hover: hover) and (pointer: fine) and (prefers-reduced-motion: no-preference)"

// The Wrapped passport: the cover opens on its hinge, stamps land as their
// page comes into view, and the data-page numbers count up once.
export default class extends Controller {
  static targets = [
    "position",
    "previous",
    "next",
    "fold",
    "map",
    "mapScroll",
    "spectrum",
  ]

  connect() {
    this.reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches
    if (this.hasMapTarget) {
      this.narrow = window.matchMedia(NARROW)
      // Turbo can snapshot the cropped mobile map before disconnect runs.
      this.mapTarget.dataset.worldViewBox ??=
        this.mapTarget.getAttribute("viewBox")
      this.narrow.addEventListener("change", this.focusMap)
      this.focusMap()
      this.motion = window.matchMedia(FOIL_MOTION)
      this.motion.addEventListener("change", this.resetFoil)
    }
    this.single = window.matchMedia("(width < 900px)")
    this.single.addEventListener("change", this.layoutBook)
    this.layoutBook()
    if (this.reduced) this.showLeaf(1)
    else this.element.classList.add("is-animated")
  }

  disconnect() {
    this.single?.removeEventListener("change", this.layoutBook)
    this.closeBook()
    this.narrow?.removeEventListener("change", this.focusMap)
    this.motion?.removeEventListener("change", this.resetFoil)
    this.resetFoil()
    this.element.classList.remove("is-animated")
  }

  open(event) {
    event.preventDefault()
    this.showLeaf(1)
    this.nextTarget.focus({ preventScroll: true })
    this.element.scrollIntoView({ block: "nearest" })
  }

  // The same leaves remain in document order for printing and without JS.
  // Keep the current leaf when rotating a phone or resizing a desktop.
  layoutBook = () => {
    const current = this.leaves?.[this.index]
    this.clearSheets()
    const single = this.single.matches
    const selector = single
      ? ".pp-closed, .pp-map-frame, .pp-spread--pair > .pp-page:not(.pp-endpaper)"
      : ".pp-closed, .pp-map-frame, .pp-spread--pair"
    this.leaves = [...this.element.querySelectorAll(selector)]
    this.index = Math.max(
      0,
      this.leaves.findIndex(
        (el) =>
          el === current ||
          el.contains(current ?? null) ||
          current?.contains(el),
      ),
    )
    this.element.classList.add("is-book")
    for (const leaf of this.leaves) leaf.classList.add("pp-sheet")
    this.showLeaf(this.index)
  }

  clearSheets() {
    this.turn?.cancel()
    for (const leaf of this.leaves || []) {
      leaf.classList.remove("pp-sheet", "is-current", "is-leaving")
    }
    this.leaves = null
  }

  closeBook() {
    this.clearSheets()
    this.element.classList.remove("is-book", "is-reading")
  }

  showLeaf(index) {
    const old = this.leaves[this.index]
    const leaf = this.leaves[index]
    if (!leaf) return
    const forward = index > this.index
    this.turn?.cancel()
    old.classList.remove("is-current")
    leaf.classList.add("is-current")
    this.index = index
    this.element.classList.toggle("is-reading", index > 0)

    if (leaf.matches(".pp-map-frame") && this.single.matches && old !== leaf) {
      this.mapScrollTarget.scrollLeft = forward
        ? 0
        : this.mapScrollTarget.scrollWidth
    }
    this.updatePosition()
    if (old !== leaf && !this.reduced) this.flip(old, leaf, forward)
    this.revealLeaf(leaf)
  }

  revealLeaf(leaf) {
    if (this.reduced) return
    leaf.querySelectorAll(".pp-stamp:not(.is-stamped)").forEach((stamp, i) => {
      this.stamp(stamp, i * STAMP_STAGGER)
    })
    if (this.counted) return
    const counts = leaf.querySelectorAll('[data-passport-target~="count"]')
    if (counts.length) {
      this.counted = true
      for (const count of counts) this.countUp(count)
    }
  }

  flip(old, leaf, forward) {
    const single =
      this.single.matches ||
      old.matches(".pp-closed") ||
      leaf.matches(".pp-closed")
    const moving = forward ? old : leaf
    const underneath = forward ? leaf : old
    old.classList.add("is-leaving")
    moving.style.zIndex = "2"
    underneath.style.zIndex = "1"
    const frames = single
      ? [
          {
            transform: "perspective(1600px) rotateY(0)",
            transformOrigin: "left",
            opacity: 1,
          },
          {
            transform: "perspective(1600px) rotateY(-87deg)",
            transformOrigin: "left",
            opacity: 0.1,
          },
        ]
      : [
          { clipPath: "inset(0 0 0 0)", filter: "brightness(1)" },
          { clipPath: "inset(0 50% 0 0)", filter: "brightness(.87)" },
          { clipPath: "inset(0 100% 0 0)", filter: "brightness(1)" },
        ]
    const options = {
      duration: single ? 410 : 620,
      direction: forward ? "normal" : "reverse",
      easing: "ease-in-out",
    }
    const animation = moving.animate(frames, options)
    // The thin sheet pivots about the stitching. Let the map underneath stay continuous.
    const fold = single
      ? null
      : this.foldTarget.animate(
          [
            { transform: "perspective(1900px) rotateY(0)", opacity: 0 },
            {
              transform: "perspective(1900px) rotateY(-34deg)",
              opacity: 0.92,
              offset: 0.22,
            },
            {
              transform: "perspective(1900px) rotateY(-146deg)",
              opacity: 0.92,
              offset: 0.78,
            },
            { transform: "perspective(1900px) rotateY(-180deg)", opacity: 0 },
          ],
          options,
        )
    const finish = () => {
      old.classList.remove("is-leaving")
      moving.style.zIndex = ""
      underneath.style.zIndex = ""
      this.turn = null
    }
    animation.onfinish = finish
    this.turn = {
      cancel: () => {
        animation.onfinish = null
        animation.cancel()
        fold?.cancel()
        finish()
      },
    }
  }

  mapScrolled() {
    if (this.leaves?.[this.index]?.matches(".pp-map-frame"))
      this.updatePosition()
  }

  onRight() {
    return (
      this.mapScrollTarget.scrollLeft > this.mapScrollTarget.clientWidth / 2
    )
  }

  updatePosition() {
    const leaf = this.leaves[this.index]
    const numbers = [
      ...leaf.querySelectorAll(".pp-page__number [aria-hidden]"),
    ].map((el) => el.textContent)
    if (this.single.matches && leaf.matches(".pp-map-frame")) {
      this.positionTarget.textContent = numbers[this.onRight() ? 1 : 0]
    } else {
      this.positionTarget.textContent = numbers.join(" — ") || "Dawarich"
    }
    this.nextTarget.disabled = this.index === this.leaves.length - 1
  }

  previous() {
    this.step(-1)
  }
  next() {
    this.step(1)
  }

  step(direction) {
    if (
      this.single.matches &&
      this.leaves[this.index].matches(".pp-map-frame") &&
      (direction === 1 ? !this.onRight() : this.onRight())
    ) {
      this.turnMap({ params: { page: direction > 0 ? 2 : 1 } })
      return
    }
    const opening = this.index === 0 && direction > 0
    this.showLeaf(this.index + direction)
    if (opening) this.nextTarget.focus({ preventScroll: true })
    if (!this.index)
      this.element.querySelector(".pp-open").focus({ preventScroll: true })
    else if (this.nextTarget.disabled)
      this.previousTarget.focus({ preventScroll: true })
  }

  key(event) {
    if (event.target?.closest("dialog")) return
    if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
    if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return
    event.preventDefault()
    this.step(event.key === "ArrowLeft" ? -1 : 1)
  }

  startSwipe(event) {
    this.touch = null
    if (event.touches.length !== 1 || event.target.closest("a, button, dialog"))
      return
    const { clientX, clientY } = event.touches[0]
    const map = event.target.closest(".pp-map-scroll")
    this.touch = { clientX, clientY, map, left: map?.scrollLeft }
  }

  endSwipe(event) {
    const start = this.touch
    this.touch = null
    if (!start || event.touches.length) return
    const dx = event.changedTouches[0].clientX - start.clientX
    const dy = event.changedTouches[0].clientY - start.clientY
    if (Math.abs(dx) < 48 || Math.abs(dx) < 1.5 * Math.abs(dy)) return
    if (start.map && this.single.matches) {
      const end = start.map.scrollWidth - start.map.clientWidth
      if (dx < 0 ? start.left < end - 1 : start.left > 1) return
    }
    this.step(dx < 0 ? 1 : -1)
  }

  stamp(element, delay = 0) {
    element.style.setProperty("--delay", `${delay}ms`)
    element.classList.add("is-stamped")
  }

  // Counts the first number in the text up from zero, keeping its separators.
  countUp(element) {
    const text = element.textContent.trim()
    const match = text.match(/\d[\d.,\s  ]*/)
    if (!match) return

    const digits = match[0].replace(/\D/g, "")
    const total = Number.parseInt(digits, 10)
    if (!Number.isFinite(total) || total < 10) return

    const separator = match[0].match(/[.,\s  ]/)?.[0] ?? ""
    const format = (value) =>
      String(value).replace(/\B(?=(\d{3})+(?!\d))/g, separator)
    const start = performance.now()
    const step = (now) => {
      const progress = Math.min((now - start) / COUNT_DURATION, 1)
      const eased = 1 - (1 - progress) ** 4
      element.textContent = text.replace(
        match[0].trimEnd(),
        format(Math.round(total * eased)),
      )
      if (progress < 1) requestAnimationFrame(step)
    }
    requestAnimationFrame(step)
  }

  turnMap({ params: { page } }) {
    const viewport = this.mapScrollTarget
    viewport.scrollTo({
      left: page === 2 ? viewport.scrollWidth - viewport.clientWidth : 0,
      behavior: this.reduced ? "instant" : "smooth",
    })
  }

  focusMap = () => {
    const { focusViewBox, worldViewBox } = this.mapTarget.dataset
    this.mapTarget.setAttribute(
      "viewBox",
      this.narrow.matches && focusViewBox ? focusViewBox : worldViewBox,
    )
  }

  // Move only the colour bands, never the cartography, grain or compass needle.
  reflect({ pointerType, currentTarget, clientX, clientY }) {
    if (pointerType === "touch" || !this.motion?.matches) return

    this.foilPointer = { x: clientX, y: clientY }
    if (this.foilFrame != null) return
    this.foilFrame = requestAnimationFrame(() => {
      this.foilFrame = null
      const rect = currentTarget.getBoundingClientRect()
      if (!rect.width || !rect.height) return

      this.setSpectrum(spectrumMotion(this.foilPointer, rect).transform)
    })
  }

  setSpectrum(transform) {
    for (const gradient of this.spectrumTargets) {
      gradient.setAttribute("gradientTransform", transform)
    }
  }

  resetFoil = () => {
    if (this.foilFrame != null) cancelAnimationFrame(this.foilFrame)
    this.foilFrame = null
    if (this.hasMapTarget) this.setSpectrum(RESTING_SPECTRUM)
  }
}
