import assert from "node:assert/strict"
import test from "node:test"
import DailyActivityScale from "controllers/daily_activity_scale_controller"

test("the scale switch changes only its own axis and preserves distances and gaps", (t) => {
  const values = [1, 2, 150, 466, 10000, null]
  const axis = { type: "linear", min: 0 }
  const updates = []
  const chart = {
    data: { datasets: [{ data: [...values] }] },
    options: { scales: { y: axis } },
    update: () => updates.push({ ...axis }),
  }
  const previous = globalThis.window
  t.after(() => {
    globalThis.window = previous
  })
  globalThis.window = {
    Chartkick: { charts: { month: { getChartObject: () => chart } } },
  }
  const control = new DailyActivityScale()
  control.element = {
    checked: true,
    getAttribute: (name) => (name === "aria-controls" ? "month" : null),
  }

  control.change()
  control.element.checked = false
  control.change()
  assert.deepEqual(updates, [
    { type: "logarithmic", min: 0.1 },
    { type: "linear", min: 0 },
  ])
  assert.deepEqual(chart.data.datasets[0].data, values)
})

test("a cached page does not keep a checked switch for a fresh linear chart", () => {
  const control = new DailyActivityScale()
  control.element = { checked: true }
  control.reset()
  assert.equal(control.element.checked, false)
})
