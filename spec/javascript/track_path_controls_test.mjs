import assert from "node:assert/strict"
import test from "node:test"

import { TrackPathControls } from "../../app/javascript/maps_maplibre/managers/track_path_controls.js"

function setup() {
  const buttons = ["original", "matched", "compare"].map((mode) => ({
    dataset: { mode },
    disabled: false,
    attributes: { "aria-pressed": String(mode === "matched") },
    setAttribute(name, value) {
      this.attributes[name] = value
    },
  }))
  const hints = buttons.map(({ dataset }) => ({
    dataset: { routeHint: dataset.mode },
    hidden: dataset.mode !== "matched",
  }))
  const nodes = {
    "[data-route-error]": { hidden: true },
    "[data-route-loading]": { hidden: true },
    "[data-route-hints]": { hidden: false },
  }
  const element = {
    dataset: { currentMode: "matched" },
    attributes: { "aria-busy": "false" },
    style: { setProperty() {} },
    getAttribute(name) {
      return this.attributes[name]
    },
    setAttribute(name, value) {
      this.attributes[name] = value
    },
    querySelector: (selector) => nodes[selector],
    querySelectorAll: (selector) =>
      selector === "[data-route-hint]" ? hints : buttons,
  }
  return {
    controls: new TrackPathControls(element),
    element,
    buttons,
    hints,
    nodes,
  }
}

test("a mode is selected only after its route is displayed, with a loading state in between", async () => {
  const { controls, element, buttons, hints, nodes } = setup()
  let finish
  const pending = controls.switchTo(
    "compare",
    () =>
      new Promise((resolve) => {
        finish = resolve
      }),
  )

  assert.equal(element.dataset.currentMode, "matched")
  assert.equal(buttons[1].attributes["aria-pressed"], "true")
  assert.ok(buttons.every((button) => button.disabled))
  assert.equal(nodes["[data-route-loading]"].hidden, false)
  assert.equal(nodes["[data-route-hints]"].hidden, true)

  finish({ properties: { color: "#6366F1" } })
  assert.equal(await pending, true)
  assert.equal(element.dataset.currentMode, "compare")
  assert.deepEqual(
    buttons.map((button) => button.attributes["aria-pressed"]),
    ["false", "false", "true"],
  )
  assert.deepEqual(
    hints.map((hint) => hint.hidden),
    [true, true, false],
  )
  assert.ok(buttons.every((button) => !button.disabled))
  assert.equal(element.attributes["aria-busy"], "false")
})

test("a failed switch keeps the current route selected and allows retry", async () => {
  const { controls, element, buttons, nodes } = setup()
  assert.equal(
    await controls.switchTo("original", async () => {
      throw new Error("offline")
    }),
    false,
  )
  assert.equal(element.dataset.currentMode, "matched")
  assert.equal(buttons[1].attributes["aria-pressed"], "true")
  assert.equal(nodes["[data-route-error]"].hidden, false)
  assert.ok(buttons.every((button) => !button.disabled))

  assert.equal(
    await controls.switchTo("original", async () => ({ properties: {} })),
    true,
  )
  assert.equal(element.dataset.currentMode, "original")
  assert.equal(nodes["[data-route-error]"].hidden, true)
})

test("a missing route does not claim the requested mode was displayed", async () => {
  const { controls, element, nodes } = setup()
  assert.equal(await controls.switchTo("compare", async () => null), false)
  assert.equal(element.dataset.currentMode, "matched")
  assert.equal(nodes["[data-route-error]"].hidden, false)
})

test("a second click while loading cannot start another route request", async () => {
  const { controls } = setup()
  let finish
  const pending = controls.switchTo(
    "original",
    () =>
      new Promise((resolve) => {
        finish = resolve
      }),
  )
  let requested = false
  assert.equal(
    await controls.switchTo("compare", async () => {
      requested = true
    }),
    false,
  )
  assert.equal(requested, false)
  finish({ properties: {} })
  await pending
})
