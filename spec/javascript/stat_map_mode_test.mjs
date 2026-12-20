import assert from "node:assert/strict"
import test from "node:test"
import StatPage from "controllers/stat_page_controller"

test("selecting a monthly map mode twice keeps it active and announced", () => {
  const controller = new StatPage()
  const visibility = {}
  controller.map = {
    getLayer: () => true,
    setLayoutProperty: (id, _, value) => {
      visibility[id] = value
    },
  }
  const button = () => ({
    classList: { toggle() {} },
    setAttribute(key, value) {
      this[key] = value
    },
  })
  controller.heatmapBtnTarget = button()
  controller.pointsBtnTarget = button()
  for (const heat of [true, true, false, false, true]) {
    if (heat) controller.toggleHeatmap()
    else controller.togglePoints()
    assert.equal(visibility["stat-heatmap"], heat ? "visible" : "none")
    assert.equal(visibility["stat-circles"], heat ? "none" : "visible")
    assert.equal(controller.heatmapBtnTarget["aria-pressed"], String(heat))
    assert.equal(controller.pointsBtnTarget["aria-pressed"], String(!heat))
  }
})
