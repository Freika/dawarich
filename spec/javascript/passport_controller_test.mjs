import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"

const source = (
  await readFile(
    new URL(
      "../../app/javascript/controllers/passport_controller.js",
      import.meta.url,
    ),
    "utf8",
  )
).replace(/^import .*\n/gm, "")
const moduleUrl = `data:text/javascript;base64,${Buffer.from(`class Controller {}\n${source}\n//# sourceURL=passport_controller.js`).toString("base64")}`
const { default: PassportController } = await import(moduleUrl)

function fakeElement(top = 0) {
  const classes = new Set()
  return {
    top,
    style: { setProperty() {} },
    classList: {
      add(...names) {
        for (const name of names) classes.add(name)
      },
      remove(...names) {
        for (const name of names) classes.delete(name)
      },
      contains: (name) => classes.has(name),
    },
    getBoundingClientRect() {
      return { top: this.top }
    },
  }
}

function environment({ reduced = false } = {}) {
  const listeners = {}
  const observed = []
  globalThis.window = {
    innerHeight: 800,
    matchMedia: (query) => ({ matches: reduced && query.includes("reduce") }),
    addEventListener: (name, handler) => {
      listeners[name] = handler
    },
    removeEventListener: (name) => {
      delete listeners[name]
    },
  }
  globalThis.IntersectionObserver = class {
    observe(element) {
      observed.push(element)
    }
    unobserve() {}
    disconnect() {}
  }
  return { listeners, observed }
}

function passport({ stamps = [] } = {}) {
  const controller = new PassportController()
  controller.element = fakeElement()
  controller.stampTargets = stamps
  controller.countTargets = []
  controller.hasMapTarget = false
  return controller
}

test("opens straight away under reduced motion", () => {
  environment({ reduced: true })
  const view = passport()

  view.connect()

  assert.equal(view.element.classList.contains("is-open"), true)
})

test("shows stamps already on screen and waits for the rest", () => {
  const { observed } = environment()
  const onScreen = fakeElement(200)
  const below = fakeElement(2400)
  const view = passport({ stamps: [onScreen, below] })

  view.connect()

  assert.equal(onScreen.classList.contains("is-stamped"), true)
  assert.equal(below.classList.contains("is-stamped"), false)
  assert.deepEqual(observed, [below])
})

test("prints every stamp", () => {
  const { listeners } = environment()
  const below = fakeElement(2400)
  const view = passport({ stamps: [below] })

  view.connect()
  listeners.beforeprint()

  assert.equal(below.classList.contains("is-stamped"), true)
})

test("swings the cover open, then starts at the map", async (t) => {
  environment()
  t.mock.timers.enable({ apis: ["setTimeout"] })
  let scrolled = false
  globalThis.document = {
    querySelector: () => ({
      scrollIntoView: () => {
        scrolled = true
      },
    }),
  }
  const view = passport()
  view.connect()

  view.open({
    preventDefault() {},
    currentTarget: { getAttribute: () => "#pp-map" },
  })
  assert.equal(view.element.classList.contains("is-opening"), true)
  assert.equal(view.element.classList.contains("is-open"), false)

  t.mock.timers.tick(1000)

  assert.equal(view.element.classList.contains("is-open"), true)
  assert.equal(scrolled, true)
})
