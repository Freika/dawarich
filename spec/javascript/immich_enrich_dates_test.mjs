import assert from "node:assert/strict"
import test from "node:test"
import { strippedSource } from "./support/stripped_source.mjs"

globalThis.CustomEvent ??= class CustomEvent extends Event {
  constructor(type, options = {}) {
    super(type, options)
    this.detail = options.detail ?? null
  }
}

async function loadImmichEnrichController() {
  const withoutImports = await strippedSource(
    "controllers/maps/immich_enrich_controller.js",
  )
  const dependencies = `
    class Controller {}
    const formatDateTime = (value) => value
    const translate = (key) => key
    const escapeHtml = (value) => value
    const maplibregl = {}
    const Flash = { show(type, message) { globalThis.scanFlash = message } }
  `
  const url = `data:text/javascript;base64,${Buffer.from(`${dependencies}\n${withoutImports}`).toString("base64")}`

  return (await import(`${url}#${Date.now()}`)).default
}

class ClassList {
  constructor(...names) {
    this.names = new Set(names)
  }
  toggle(name) {
    if (this.names.has(name)) this.names.delete(name)
    else this.names.add(name)
  }
  add(name) {
    this.names.add(name)
  }
  remove(name) {
    this.names.delete(name)
  }
  contains(name) {
    return this.names.has(name)
  }
}

const section = () => ({ classList: new ClassList("hidden"), textContent: "" })

async function buildPanel({ start, end, mapController }) {
  const ImmichEnrichController = await loadImmichEnrichController()
  const controller = new ImmichEnrichController()
  controller.element = { classList: new ClassList("hidden") }
  controller.startDateTarget = { value: start }
  controller.endDateTarget = { value: end }
  controller.toleranceTarget = { value: "30" }
  controller.hasStartDateTarget = true
  controller.hasEndDateTarget = true
  controller.hasScanButtonTarget = false
  for (const name of ["scanForm", "loading", "loadingText", "results"]) {
    controller[`${name}Target`] = section()
  }
  controller.toggleBtnValue = ""
  controller.application = {
    getControllerForElementAndIdentifier: () => mapController,
  }
  globalThis.document = Object.assign(new EventTarget(), {
    querySelector: () => ({}),
    getElementById: () => null,
  })
  globalThis.window = {
    location: { href: "http://localhost/map/v2" },
    history: { replaceState() {} },
  }
  controller.connect()
  return controller
}

function mapShowing(start, end) {
  return {
    startDateValue: start,
    endDateValue: end,
    setDateRange(startAt, endAt) {
      this.startDateValue = startAt
      this.endDateValue = endAt
    },
  }
}

const nextTick = () => new Promise((resolve) => setImmediate(resolve))

test("opening the panel takes the dates the map moved to after page load", async () => {
  const map = {
    startDateValue: "2026-04-12T00:00:00+00:00",
    endDateValue: "2026-04-15T23:59:00+00:00",
  }
  const panel = await buildPanel({
    start: "2026-04-12",
    end: "2026-04-15",
    mapController: map,
  })

  map.startDateValue = "2026-03-01T00:00:00+00:00"
  map.endDateValue = "2026-03-31T23:59:00+00:00"
  panel.toggle()

  assert.equal(panel.startDateTarget.value, "2026-03-01")
  assert.equal(panel.endDateTarget.value, "2026-03-31")
})

test("opening the panel keeps dates the user typed", async () => {
  const map = {
    startDateValue: "2026-04-12T00:00:00+00:00",
    endDateValue: "2026-04-15T23:59:00+00:00",
  }
  const panel = await buildPanel({
    start: "2026-04-12",
    end: "2026-04-15",
    mapController: map,
  })

  panel.toggle()
  panel.startDateTarget.value = "2026-01-05"
  panel.toggle()
  map.startDateValue = "2026-03-01T00:00:00+00:00"
  map.endDateValue = "2026-03-31T23:59:00+00:00"
  panel.toggle()

  assert.equal(panel.startDateTarget.value, "2026-01-05")
  assert.equal(panel.endDateTarget.value, "2026-04-15")
})

test("opening the panel keeps the server dates while the map controller is not connected", async () => {
  const panel = await buildPanel({
    start: "2026-04-12",
    end: "2026-04-15",
    mapController: null,
  })

  panel.toggle()

  assert.equal(panel.startDateTarget.value, "2026-04-12")
  assert.equal(panel.endDateTarget.value, "2026-04-15")
})

test("the open panel follows a day picked on the timeline", async () => {
  const map = mapShowing(
    "2026-04-12T00:00:00+00:00",
    "2026-04-15T23:59:00+00:00",
  )
  const panel = await buildPanel({
    start: "2026-04-12",
    end: "2026-04-15",
    mapController: map,
  })
  panel.toggle()

  document.dispatchEvent(new CustomEvent("timeline-feed:date-navigated"))
  map.startDateValue = "2026-04-20T00:00:00+00:00"
  map.endDateValue = "2026-04-20T23:59:00+00:00"
  await nextTick()

  assert.equal(panel.startDateTarget.value, "2026-04-20")
  assert.equal(panel.endDateTarget.value, "2026-04-20")
})

test("after a scan the panel follows the map again", async () => {
  const map = mapShowing(
    "2026-04-12T00:00:00+00:00",
    "2026-04-15T23:59:00+00:00",
  )
  const panel = await buildPanel({
    start: "2026-04-12",
    end: "2026-04-15",
    mapController: map,
  })
  globalThis.fetch = async () => {
    throw new Error("offline")
  }
  const consoleError = console.error
  console.error = () => {}

  panel.toggle()
  panel.startDateTarget.value = "2026-01-05"
  await panel.scan()
  console.error = consoleError
  assert.equal(map.startDateValue, "2026-01-05T00:00")
  map.startDateValue = "2026-03-01T00:00:00+00:00"
  map.endDateValue = "2026-03-31T23:59:00+00:00"
  panel.toggle()
  panel.toggle()

  assert.equal(panel.startDateTarget.value, "2026-03-01")
  assert.equal(panel.endDateTarget.value, "2026-03-31")
})

test("while the map shows its page-load range the panel shows the dates the server rendered it with", async () => {
  const map = mapShowing(
    "2026-04-11T17:00:00-07:00",
    "2026-04-15T16:59:00-07:00",
  )
  map.defaultDateRange = {
    startValue: map.startDateValue,
    endValue: map.endDateValue,
    startDate: "2026-04-12",
    endDate: "2026-04-15",
  }
  const panel = await buildPanel({
    start: "2026-04-01",
    end: "2026-04-02",
    mapController: map,
  })

  assert.equal(panel.startDateTarget.value, "2026-04-12")
  assert.equal(panel.endDateTarget.value, "2026-04-15")
})

test("reconnecting after a Turbo visit takes the dates of the new map", async () => {
  const map = mapShowing(
    "2026-04-20T00:00:00+02:00",
    "2026-04-20T23:59:00+02:00",
  )
  const panel = await buildPanel({
    start: "2026-04-12",
    end: "2026-04-15",
    mapController: map,
  })

  assert.equal(panel.startDateTarget.value, "2026-04-20")
  assert.equal(panel.endDateTarget.value, "2026-04-20")
})

test("Immich asset IDs are single URL components and never enter the HTML template", async () => {
  const panel = await buildPanel({
    start: "2026-04-12",
    end: "2026-04-15",
    mapController: mapShowing("2026-04-12", "2026-04-15"),
  })
  const wrapper = { dataset: {} }
  const image = {}
  const link = {}
  const item = {
    dataset: {},
    querySelector: (selector) =>
      ({ ".enrich-thumb-wrapper": wrapper, img: image, a: link })[selector],
  }
  document.createElement = () => item
  panel.immichUrlValue = "https://photos.example.com/library/"
  const id = 'a "quoted" photo/1?#'
  panel.buildMatchItem(
    {
      immich_asset_id: id,
      filename: "image.jpg",
      match_method: "nearest",
      time_delta_seconds: 10,
      latitude: 12,
      longitude: 34,
    },
    0,
  )
  assert.ok(!item.innerHTML.includes(id))
  assert.equal(
    image.src,
    "/api/v1/photos/a%20%22quoted%22%20photo%2F1%3F%23/thumbnail?source=immich",
  )
  assert.equal(wrapper.dataset.thumbUrl, image.src)
  assert.equal(
    link.href,
    "https://photos.example.com/library/photos/a%20%22quoted%22%20photo%2F1%3F%23",
  )
})

test("the scan panel keeps polling the same scan through both queue and worker leases", async (t) => {
  const panel = await buildPanel({ start: "2026-04-12", end: "2026-04-15" })
  const paths = []
  const result = { matches: [{ immich_asset_id: "asset-1" }] }
  panel.waitForScan = async () => {}
  let rendered
  panel.renderResults = (data) => {
    rendered = data
  }
  t.mock.method(globalThis, "fetch", async (path) => {
    paths.push(path)
    if (paths.length <= 240)
      return Response.json({ scan_id: "scan-1" }, { status: 202 })
    return Response.json(result)
  })
  await panel.scan()
  assert.deepEqual(paths, [
    "/api/v1/immich/enrich/scan",
    ...Array(240).fill("/api/v1/immich/enrich/scan/scan-1"),
  ])
  assert.deepEqual(rendered, result)
  panel.disconnect()
})

test("leaving the map stops scan polling", async (t) => {
  const panel = await buildPanel({ start: "2026-04-12", end: "2026-04-15" })
  panel.hasScanButtonTarget = true
  panel.scanButtonTarget = { disabled: false }
  panel.waitForScan = async () => panel.disconnect()
  const request = t.mock.method(globalThis, "fetch", async () =>
    Response.json({ scan_id: "scan-1" }, { status: 202 }),
  )
  await panel.scan()
  assert.equal(request.mock.callCount(), 1)
  assert.ok(panel.scanRequest.signal.aborted)
  panel.connect()
  assert.equal(panel.scanButtonTarget.disabled, false)
  assert.equal(panel.scanFormTarget.classList.contains("hidden"), false)
  assert.equal(panel.loadingTarget.classList.contains("hidden"), true)
  panel.disconnect()
})

test("scan rejections use the interface translations for busy and limit messages", async (t) => {
  const panel = await buildPanel({ start: "2026-04-12", end: "2026-04-15" })
  panel.waitForScan = async () => {}
  const responses = [
    Response.json({ error: "busy" }, { status: 429 }),
    Response.json({ scan_id: "scan-1" }, { status: 202 }),
    Response.json({ error: "limit", error_code: "limit_reached" }),
  ]
  t.mock.method(globalThis, "fetch", async () => responses.shift())
  await panel.scan()
  assert.equal(globalThis.scanFlash, "immich_scan.busy")
  panel.disconnect()
  panel.connect()
  await panel.scan()
  assert.equal(globalThis.scanFlash, "immich_scan.limit_reached")
  panel.disconnect()
  delete globalThis.scanFlash
})
