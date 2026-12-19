import assert from "node:assert/strict"
import test from "node:test"
import PassportController from "controllers/passport_controller"

function fakeElement() {
  const classes = new Set()
  return {
    style: { setProperty() {} },
    classList: {
      add(...names) {
        for (const name of names) classes.add(name)
      },
      remove(...names) {
        for (const name of names) classes.delete(name)
      },
      toggle(name, visible) {
        if (visible) classes.add(name)
        else classes.delete(name)
      },
      contains: (name) => classes.has(name),
    },
    matches: () => false,
    contains: () => false,
    querySelectorAll: () => [],
    focus() {},
  }
}

function environment({ reduced = false } = {}) {
  globalThis.window = {
    matchMedia: (query) => ({
      matches: reduced && query.includes("reduce"),
      addEventListener() {},
      removeEventListener() {},
    }),
  }
}

function passport() {
  const controller = new PassportController()
  controller.element = fakeElement()
  const leaves = Array.from({ length: 4 }, fakeElement)
  controller.element.querySelectorAll = () => leaves
  controller.element.querySelector = () => fakeElement()
  controller.element.scrollIntoView = () => {}
  controller.nextTarget = fakeElement()
  controller.previousTarget = fakeElement()
  controller.positionTarget = fakeElement()
  controller.hasMapTarget = false
  controller.spectrumTargets = []
  return controller
}

test("reduced motion opens the first spread and skips animation in both directions", () => {
  environment({ reduced: true })
  const view = passport()
  view.connect()
  assert.equal(view.index, 1)
  view.next()
  assert.equal(view.index, 2)
  view.next()
  assert.equal(view.nextTarget.disabled, true)
  view.previous()
  assert.equal(view.index, 2)
  assert.equal(view.nextTarget.disabled, false)
  view.previous()
  view.previous()
  assert.equal(view.index, 0)
})

test("turns the cover, stamps the next sheet once, and restores the reading order on disconnect", () => {
  environment()
  const view = passport()
  const flips = []
  view.flip = (_old, _leaf, forward) => flips.push(forward)
  view.connect()
  const sheets = view.leaves
  const stamp = fakeElement()
  sheets[2].querySelectorAll = (selector) =>
    selector.includes(".pp-stamp") && !stamp.classList.contains("is-stamped")
      ? [stamp]
      : []
  view.open({ preventDefault() {} })
  assert.equal(stamp.classList.contains("is-stamped"), false)
  view.key({ key: "ArrowRight", preventDefault() {} })
  assert.equal(stamp.classList.contains("is-stamped"), true)
  view.previous()
  assert.deepEqual(flips, [true, true, false])
  assert.equal(sheets[1].classList.contains("is-current"), true)
  view.disconnect()
  assert.ok(sheets.every((s) => !s.classList.contains("pp-sheet")))
})

test("keeps the book in place while viewing an expanded award", () => {
  const view = passport()
  view.step = () => assert.fail("page turned behind the dialog")
  const target = { closest: (selector) => selector.includes("dialog") }
  view.key({ target, key: "ArrowRight" })
  view.startSwipe({ target, touches: [{ clientX: 240, clientY: 120 }] })
  view.endSwipe({
    touches: [],
    changedTouches: [{ clientX: 20, clientY: 120 }],
  })
})

test("a swipe inside the map only turns a leaf after reaching the edge", () => {
  const view = passport()
  view.single = { matches: true }
  const steps = []
  view.step = (direction) => steps.push(direction)
  const map = { clientWidth: 350, scrollWidth: 700, scrollLeft: 0 }
  const swipe = () => {
    view.startSwipe({
      touches: [{ clientX: 240, clientY: 120 }],
      target: {
        closest: (selector) => (selector === ".pp-map-scroll" ? map : null),
      },
    })
    view.endSwipe({
      touches: [],
      changedTouches: [{ clientX: 40, clientY: 123 }],
    })
  }
  swipe()
  assert.deepEqual(steps, [])
  map.scrollLeft = 350
  swipe()
  assert.deepEqual(steps, [1])
})

test("moves only the foil on a fine pointer and restores it on leave", (t) => {
  environment()
  const view = passport()
  view.motion = { matches: true }
  view.hasMapTarget = true
  const transforms = []
  view.spectrumTargets = ["ocean", "copper", "compass"].map((_, index) => ({
    setAttribute(key, value) {
      assert.equal(key, "gradientTransform")
      transforms[index] = value
    },
  }))
  const frames = new Map()
  globalThis.requestAnimationFrame = (cb) => {
    frames.set(1, cb)
    return 1
  }
  globalThis.cancelAnimationFrame = (id) => frames.delete(id)
  t.after(() => {
    delete globalThis.requestAnimationFrame
    delete globalThis.cancelAnimationFrame
  })
  const event = {
    currentTarget: {
      getBoundingClientRect: () => ({
        left: 0,
        top: 0,
        width: 100,
        height: 100,
      }),
    },
    clientX: 75,
    clientY: 25,
    pointerType: "mouse",
  }
  view.reflect({ ...event, pointerType: "touch" })
  assert.equal(frames.size, 0)
  view.motion.matches = false
  view.reflect(event)
  assert.equal(frames.size, 0)
  view.motion.matches = true
  view.reflect({ ...event, clientX: 0 })
  view.reflect(event)
  frames.get(1)()
  assert.deepEqual(
    transforms,
    Array(3).fill("rotate(13.5 150 130) translate(7 -4)"),
  )
  view.reflect(event)
  view.resetFoil()
  assert.equal(frames.size, 0)
  assert.deepEqual(transforms, Array(3).fill("rotate(8 150 130)"))
})

test("restores the full chart from a mobile Turbo snapshot", () => {
  const view = passport()
  const world = "-190 -92 380 160"
  const focus = "-20 -76 66 56"
  let box = focus
  view.mapTarget = {
    dataset: { focusViewBox: focus, worldViewBox: world },
    getAttribute: () => box,
    setAttribute: (_name, value) => {
      box = value
    },
  }
  view.hasMapTarget = true
  environment()
  const narrow = {
    matches: false,
    addEventListener() {},
    removeEventListener() {},
  }
  globalThis.window.matchMedia = () => narrow
  view.connect()
  assert.equal(box, world)
  narrow.matches = true
  view.focusMap()
  assert.equal(box, focus)
  view.disconnect()
})

test("turns the map by a full leaf and respects reduced motion", () => {
  const view = passport()
  const moves = []
  view.mapScrollTarget = {
    clientWidth: 358,
    scrollWidth: 716,
    scrollTo: (options) => moves.push(options),
  }
  view.turnMap({ params: { page: 2 } })
  view.reduced = true
  view.turnMap({ params: { page: 1 } })
  assert.deepEqual(moves, [
    { left: 358, behavior: "smooth" },
    { left: 0, behavior: "instant" },
  ])
})
