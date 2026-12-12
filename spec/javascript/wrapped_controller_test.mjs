import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"

const source = (
  await readFile(
    new URL(
      "../../app/javascript/controllers/wrapped_controller.js",
      import.meta.url,
    ),
    "utf8",
  )
).replace(/^import .*\n/gm, "")
const prelude = "class Controller {}\nconst Flash = { show() {} }\n"
const moduleUrl = `data:text/javascript;base64,${Buffer.from(`${prelude}${source}\n//# sourceURL=wrapped_controller.js`).toString("base64")}`
const { default: WrappedController } = await import(moduleUrl)

function wrapped() {
  const controller = new WrappedController()
  controller.initialize()
  controller.submits = 0
  controller.formTarget = {
    requestSubmit: () => {
      controller.submits += 1
    },
  }
  controller.shareButtonTargets = []
  return controller
}

function stubFetch({ hold = false } = {}) {
  const requests = []
  const pending = []
  globalThis.fetch = (url, { signal } = {}) => {
    requests.push(url)
    const response = {
      ok: true,
      blob: () => Promise.resolve(new Blob([`png ${requests.length}`])),
    }
    if (!hold) return Promise.resolve(response)
    return new Promise((resolve, reject) => {
      signal?.addEventListener("abort", () =>
        reject(new DOMException("aborted", "AbortError")),
      )
      pending.push(() => resolve(response))
    })
  }
  return {
    requests,
    release: () => {
      for (const go of pending.splice(0)) go()
    },
  }
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 0))

function stubObserver() {
  const observers = []
  globalThis.IntersectionObserver = class {
    constructor(callback) {
      this.callback = callback
      this.observed = new Set()
      observers.push(this)
    }
    observe(element) {
      this.observed.add(element)
    }
    unobserve(element) {
      this.observed.delete(element)
    }
    disconnect() {
      this.observed.clear()
    }
    enter(element) {
      this.callback([{ target: element, isIntersecting: true }])
    }
  }
  return observers
}

function shareButton(scene = "summary") {
  return {
    dataset: {
      wrappedSceneParam: scene,
      wrappedUrlParam: `/card/${scene}.png`,
    },
  }
}

const card = { params: { scene: "summary", url: "/card/summary.png" } }

test("a toggle changed while a save is in flight is submitted after it", () => {
  const controller = wrapped()

  controller.save()
  controller.save()
  controller.save()
  assert.equal(controller.submits, 1)

  controller.invalidate()
  assert.equal(controller.submits, 2)

  controller.invalidate()
  assert.equal(controller.submits, 2)
})

test("a share button scrolled into view prefetches its card once", async () => {
  stubObserver()
  const { requests } = stubFetch()
  const controller = wrapped()
  const share = shareButton()
  const download = shareButton()

  controller.shareButtonTargetConnected(share)
  controller.shareButtonTargetConnected(download)
  const { visibility } = controller
  visibility.enter(share)
  visibility.enter(download)
  await settle()

  assert.deepEqual(requests, ["/card/summary.png"])
  assert.equal(visibility.observed.size, 0)
})

test("share uses the prefetched card without a new request", async () => {
  stubObserver()
  const { requests } = stubFetch()
  const controller = wrapped()
  const shared = []
  controller.shareFile = (file, scene) => shared.push([file, scene])

  controller.shareButtonTargetConnected(shareButton())
  controller.visibility.enter(shareButton())
  await settle()
  controller.share(card)

  assert.equal(requests.length, 1)
  assert.equal(shared[0][1], "summary")
})

test("share during a prefetch waits for it instead of rendering again", async () => {
  stubObserver()
  const { requests, release } = stubFetch({ hold: true })
  const controller = wrapped()
  const shared = []
  controller.shareFile = (file, scene) => shared.push([file, scene])

  controller.shareButtonTargetConnected(shareButton())
  controller.visibility.enter(shareButton())
  const sharing = controller.share(card)
  release()
  await sharing

  assert.equal(requests.length, 1)
  assert.equal(shared.length, 1)
})

test("a save during a share fetch never caches the old card", async () => {
  stubObserver()
  const { requests, release } = stubFetch({ hold: true })
  const controller = wrapped()
  controller.shareFile = () => {}

  const sharing = controller.share(card)
  controller.invalidate()
  release()
  await sharing

  assert.equal(controller.cards.size, 0)
  assert.equal(requests.length, 1)
})

test("a save watches the share buttons again, even when it failed and nothing was re-rendered", async () => {
  stubObserver()
  const { requests } = stubFetch()
  const controller = wrapped()
  const share = shareButton()
  controller.shareButtonTargets = [share]

  controller.shareButtonTargetConnected(share)
  controller.visibility.enter(share)
  await settle()
  controller.invalidate()

  assert.equal(controller.visibility.observed.has(share), true)
  controller.visibility.enter(share)
  await settle()
  assert.equal(requests.length, 2)
})
