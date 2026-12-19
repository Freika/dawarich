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
  controller.element = { inert: false }
  controller.initialize()
  controller.submits = 0
  controller.formTarget = {
    requestSubmit: () => {
      controller.submits += 1
    },
  }
  controller.shareButtonTargets = []
  controller.rotateButtonTargets = []
  return controller
}

function stubFetch({ hold = false } = {}) {
  const requests = []
  const pending = []
  globalThis.fetch = (url, { signal } = {}) => {
    requests.push(url)
    const response = {
      ok: true,
      blob: () =>
        Promise.resolve(
          new Blob([`png ${requests.length}`], { type: "image/png" }),
        ),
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

test("a sign-in page returned after logout is never cached, shared or downloaded", async () => {
  globalThis.fetch = async () =>
    new Response("<html>sign in</html>", {
      headers: { "Content-Type": "text/html; charset=utf-8" },
    })
  const controller = wrapped()
  controller.shareFile = controller.saveFile = () =>
    assert.fail("exported HTML")
  controller.prefetch(card.params.scene, card.params.url)
  await settle()
  assert.equal(controller.cards.size, 0)
  await controller.share(card)
  await controller.download(card)
  assert.equal(controller.cards.size, 0)
})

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

test("a successful save watches existing share buttons again", async () => {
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

test("visibility changes block cached cards until the last save succeeds", async () => {
  const { requests } = stubFetch()
  const controller = wrapped()
  const button = shareButton()
  controller.shareButtonTargets = [button]
  const sent = []
  controller.shareFile = controller.saveFile = (file) => sent.push(file)
  controller.cards.set("summary", "old map")

  controller.save()
  controller.save()
  assert.equal(button.disabled, true)
  assert.equal(controller.cards.size, 0)
  controller.invalidate({ detail: { success: true } })
  await controller.share(card)
  controller.invalidate({
    detail: { success: false, fetchResponse: { statusCode: 422 } },
  })
  await controller.download(card)
  assert.deepEqual(sent, [])
  assert.deepEqual(requests, [])
  assert.equal(button.disabled, true)

  controller.save()
  controller.invalidate({ detail: { success: true } })
  assert.equal(button.disabled, false)
  await controller.download(card)
  assert.equal(sent.length, 1)
  assert.equal(await sent[0].text(), "png 1")
})

test("saving visibility cancels an in-flight download", async () => {
  const { release } = stubFetch({ hold: true })
  const controller = wrapped()
  const saved = []
  controller.saveFile = (file) => saved.push(file)
  const download = controller.download(card)
  controller.save()
  release()
  await download
  assert.deepEqual(saved, [])
})

test("visibility-only saves leave the existing link and expiry alone", () => {
  const controller = wrapped()
  const formData = new FormData()
  formData.append("enabled", "0")
  formData.append("enabled", "1")
  controller.save({ target: { name: "visibility[map]" } })
  controller.prepareForm({ formData })
  assert.equal(formData.has("enabled"), false)

  controller.save({ target: { name: "enabled" } })
  controller.invalidate({ detail: { success: true } })
  formData.append("enabled", "1")
  controller.prepareForm({ formData })
  assert.equal(formData.get("enabled"), "1")
})

test("queued saves omit stale controls and retry only unsaved changes", () => {
  const controller = wrapped()
  const submit = () => {
    const formData = new FormData()
    formData.append("source", "wrapped")
    formData.append("enabled", "1")
    formData.append("visibility[map]", "0")
    formData.append("visibility[monthly]", "0")
    formData.append("visibility[monthly]", "1")
    controller.prepareForm({ formData })
    return Array.from(formData)
  }

  controller.save({ target: { name: "visibility[map]" } })
  assert.deepEqual(submit(), [
    ["source", "wrapped"],
    ["visibility[map]", "0"],
  ])
  controller.save({ target: { name: "visibility[monthly]" } })
  controller.invalidate({ detail: { success: true } })
  assert.deepEqual(submit(), [
    ["source", "wrapped"],
    ["visibility[monthly]", "0"],
    ["visibility[monthly]", "1"],
  ])
  controller.invalidate({
    detail: { success: false, fetchResponse: { statusCode: 422 } },
  })
  controller.save({ target: { name: "enabled" } })
  assert.deepEqual(submit(), [
    ["source", "wrapped"],
    ["enabled", "1"],
    ["visibility[monthly]", "0"],
    ["visibility[monthly]", "1"],
  ])
})

test(
  "another tab's save blocks stale controls and cards until that year reloads",
  { timeout: 2000 },
  async (t) => {
    const editor = wrapped()
    const viewer = wrapped()
    const otherYear = wrapped()
    for (const controller of [editor, viewer, otherYear]) {
      controller.yearValue = controller === otherYear ? 2024 : 2025
      controller.connect()
      t.after(() => controller.disconnect())
      controller.cards.set("summary", "old map")
    }
    viewer.shareButtonTargets = [shareButton()]
    const reload = new Promise((resolve) => {
      viewer.reloadPage = resolve
    })
    editor.save({ target: { name: "visibility[map]" } })
    editor.invalidate({ detail: { success: true } })
    await reload
    assert.equal(viewer.cards.size, 0)
    assert.equal(viewer.shareButtonTargets[0].disabled, true)
    assert.equal(otherYear.cards.get("summary"), "old map")

    const sent = []
    viewer.shareFile = viewer.saveFile = (file) => sent.push(file)
    await viewer.share(card)
    await viewer.download(card)
    viewer.save({ target: { name: "enabled" } })
    assert.equal(viewer.submits, 0)
    assert.deepEqual(sent, [])
  },
)

test("a remote save waits for pending edits to finish before reload", () => {
  const viewer = wrapped()
  let reloads = 0
  viewer.reloadPage = () => reloads++
  viewer.save({ target: { name: "visibility[map]" } })
  viewer.save({ target: { name: "visibility[counts]" } })
  viewer.externalUpdate()
  assert.equal(viewer.element.inert, true)
  assert.equal(reloads, 0)
  viewer.invalidate({ detail: { success: true } })
  assert.equal(viewer.submits, 2)
  assert.equal(reloads, 0)
  viewer.invalidate({ detail: { success: true } })
  assert.equal(reloads, 1)
  assert.equal(viewer.sharingBlocked, true)
})

test("queued changes use the last saved sharing version and stop on a conflict", () => {
  const controller = wrapped()
  const token = { value: "before" }
  controller.formTarget.elements = { sharing_version: token }
  const versions = []
  controller.formTarget.requestSubmit = () => versions.push(token.value)
  let reloads = 0
  controller.reloadPage = () => reloads++
  controller.save({ target: { name: "enabled" } })
  controller.save({ target: { name: "visibility[map]" } })
  controller.invalidate({
    detail: {
      success: true,
      fetchResponse: {
        response: new Response(null, {
          headers: { "X-Digest-Sharing-Version": "after" },
        }),
      },
    },
  })
  assert.deepEqual(versions, ["before", "after"])
  controller.save({ target: { name: "visibility[city_names]" } })
  controller.invalidate({
    detail: { success: false, fetchResponse: { statusCode: 409 } },
  })
  assert.equal(reloads, 1)
  assert.equal(controller.element.inert, true)
  assert.equal(controller.sharingBlocked, true)
  assert.deepEqual(versions, ["before", "after"])
})

for (const detail of [{ success: false }, {}]) {
  test(
    "a failed or aborted revoke restores the last confirmed switch and warns the owner " +
      JSON.stringify(detail),
    () => {
      const controller = wrapped()
      controller.hasEnabledTarget = true
      controller.enabledTarget = {
        name: "enabled",
        defaultChecked: true,
        checked: false,
      }
      controller.saveErrorTarget = { hidden: true }
      controller.rotateButtonTargets = [{ disabled: false }]
      controller.save({ target: controller.enabledTarget })
      assert.equal(controller.rotateButtonTargets[0].disabled, true)
      controller.invalidate({ detail })
      assert.equal(controller.enabledTarget.checked, true)
      assert.equal(controller.saveErrorTarget.hidden, false)
      assert.equal(controller.sharingBlocked, true)
      assert.equal(controller.rotateButtonTargets[0].disabled, true)
      assert.equal(controller.formTarget.inert, true)
    },
  )
}

test("a network failure after another tab saves leaves the reload action available", () => {
  const controller = wrapped()
  controller.saveErrorTarget = { hidden: true }
  controller.save({ target: { name: "visibility[map]" } })
  controller.externalUpdate()
  assert.equal(controller.element.inert, true)
  controller.invalidate({ detail: { success: false } })
  assert.equal(controller.element.inert, false)
  assert.equal(controller.formTarget.inert, true)
  assert.equal(controller.saveErrorTarget.hidden, false)
})

test("a rejected expiry edit restores the last confirmed duration and blocks copying", () => {
  const controller = wrapped()
  controller.saveErrorTarget = { hidden: true }
  const expiry = { name: "expiration", value: "never" }
  controller.formTarget.elements = { expiration: expiry }
  controller.save({ target: expiry })
  controller.invalidate({ detail: { success: true } })
  expiry.value = "1h"
  controller.save({ target: expiry })
  controller.invalidate({
    detail: { success: false, fetchResponse: { statusCode: 422 } },
  })
  assert.equal(expiry.value, "never")
  assert.equal(controller.formTarget.inert, true)
  assert.equal(controller.saveErrorTarget.hidden, false)
})
