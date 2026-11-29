import { Controller } from "@hotwired/stimulus"

/**
 * Steps through the Insights regular-route slides: a scroll-snapped strip
 * that swipes on touch, with previous/next buttons that wrap around, one dot
 * per route, and the arrow keys while the strip has focus. Slides out of
 * view are inert, so Tab never lands on a link nobody can see.
 */
export default class extends Controller {
  static targets = ["track", "slide", "dot", "status"]

  connect() {
    this.update()
  }

  previous() {
    this.go(this.index() - 1)
  }

  next() {
    this.go(this.index() + 1)
  }

  select(event) {
    this.go(Number(event.currentTarget.dataset.index))
  }

  keydown(event) {
    if (event.key === "ArrowLeft") this.previous()
    else if (event.key === "ArrowRight") this.next()
    else return
    event.preventDefault()
  }

  update() {
    const current = this.index()
    this.slideTargets.forEach((slide, index) => {
      slide.inert = index !== current
    })
    this.dotTargets.forEach((dot, index) => {
      dot.setAttribute("aria-current", index === current ? "true" : "false")
    })
    if (this.hasStatusTarget) {
      this.statusTarget.textContent =
        this.slideTargets[current]?.getAttribute("aria-label") || ""
    }
  }

  go(index) {
    const total = this.slideTargets.length
    if (!total) return

    const slide = this.slideTargets[(index + total) % total]
    const reduceMotion = window.matchMedia(
      "(prefers-reduced-motion: reduce)",
    ).matches
    this.trackTarget.scrollTo({
      left: slide.offsetLeft - this.trackTarget.offsetLeft,
      behavior: reduceMotion ? "auto" : "smooth",
    })
  }

  index() {
    const left = this.trackTarget.scrollLeft + this.trackTarget.offsetLeft
    let nearest = 0
    this.slideTargets.forEach((slide, index) => {
      const distance = Math.abs(slide.offsetLeft - left)
      if (distance < Math.abs(this.slideTargets[nearest].offsetLeft - left))
        nearest = index
    })
    return nearest
  }
}
