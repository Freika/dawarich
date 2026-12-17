import { Controller } from "@hotwired/stimulus"

const COVER_SWING = 600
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
    if (this.reduced) {
      this.element.classList.add("is-open")
      return
    }

    this.element.classList.add("is-animated")
    this.stampAll = () => {
      for (const stamp of this.stampTargets) this.stamp(stamp)
    }
    window.addEventListener("beforeprint", this.stampAll)
    this.observer = new IntersectionObserver(
      (entries) => this.reveal(entries),
      { threshold: 0.35 },
    )
    for (const stamp of this.stampTargets) {
      // Stamps already on screen are printed; only those further down land as they arrive.
      if (stamp.getBoundingClientRect().top < window.innerHeight) {
        this.stamp(stamp)
      } else {
        this.observer.observe(stamp)
      }
    }
    for (const count of this.countTargets) this.observer.observe(count)
  }

  disconnect() {
    this.observer?.disconnect()
    window.removeEventListener("beforeprint", this.stampAll)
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
      this.element.classList.add("is-open")
      target.scrollIntoView()
      return
    }

    // Once the cover has swung edge-on the passport is open and starts at the map.
    this.element.classList.add("is-opening")
    this.openTimer = setTimeout(() => {
      this.element.classList.add("is-open")
      this.element.classList.remove("is-opening")
      target.scrollIntoView({ block: "start" })
    }, COVER_SWING)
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
      this.stamp(entry.target, order * STAMP_STAGGER)
      order += 1
    }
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

  // On a phone the world is too wide to read, so the map zooms to the places visited.
  focusMap() {
    if (!this.hasMapTarget) return

    const focus = this.mapTarget.dataset.focusViewBox
    if (focus && window.matchMedia(NARROW).matches) {
      this.mapTarget.setAttribute("viewBox", focus)
    }
  }
}
