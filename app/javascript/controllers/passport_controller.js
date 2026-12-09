import { Controller } from "@hotwired/stimulus"

const OPEN_SCROLL_DELAY = 420
const STAMP_STAGGER = 140
const COUNT_DURATION = 1100
const NARROW = "(max-width: 640px)"

// The Wrapped passport: the cover opens on its hinge, stamps land as their
// page comes into view, and the data-page numbers count up once.
export default class extends Controller {
  static targets = ["cover", "stamp", "count", "map"]

  connect() {
    this.reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches
    this.focusMap()
    if (this.reduced) return

    this.element.classList.add("is-animated")
    this.observer = new IntersectionObserver(
      (entries) => this.reveal(entries),
      { threshold: 0.35 },
    )
    for (const element of [...this.stampTargets, ...this.countTargets]) {
      this.observer.observe(element)
    }
  }

  disconnect() {
    this.observer?.disconnect()
    clearTimeout(this.openTimer)
    this.element.classList.remove("is-animated", "is-opening")
  }

  open(event) {
    const target = document.querySelector(
      event.currentTarget.getAttribute("href"),
    )
    if (!target) return

    event.preventDefault()
    if (this.reduced) {
      target.scrollIntoView()
      return
    }

    this.element.classList.add("is-opening")
    this.openTimer = setTimeout(() => {
      target.scrollIntoView({ behavior: "smooth", block: "start" })
    }, OPEN_SCROLL_DELAY)
  }

  reveal(entries) {
    let order = 0
    for (const entry of entries) {
      if (!entry.isIntersecting) continue

      this.observer.unobserve(entry.target)
      if (this.countTargets.includes(entry.target)) {
        this.countUp(entry.target)
        continue
      }
      entry.target.style.setProperty("--delay", `${order * STAMP_STAGGER}ms`)
      entry.target.classList.add("is-stamped")
      order += 1
    }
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

  // On a phone the world is too wide to read, so the map zooms to the places visited.
  focusMap() {
    if (!this.hasMapTarget) return

    const focus = this.mapTarget.dataset.focusViewBox
    if (focus && window.matchMedia(NARROW).matches) {
      this.mapTarget.setAttribute("viewBox", focus)
    }
  }
}
