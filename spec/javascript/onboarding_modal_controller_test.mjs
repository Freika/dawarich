import assert from "node:assert/strict"
import test from "node:test"
import { strippedSource } from "./support/stripped_source.mjs"

const stubs = `
class Controller {}
const Flash = {}
const translate = (key) => key
`
const source = await strippedSource(
  "controllers/onboarding_modal_controller.js",
)
const { default: OnboardingModalController } = await import(
  `data:text/javascript;base64,${Buffer.from(stubs + source).toString("base64")}`
)

const patches = []
globalThis.fetch = async (url, { method }) => {
  patches.push({ url, method })
  return { ok: true }
}
globalThis.window = { location: { search: "" } }
globalThis.document = {
  addEventListener() {},
  removeEventListener() {},
  querySelector: () => ({ content: "token" }),
}

// A <dialog> that runs its close listeners when closed, as the browser does.
function dialog() {
  const listeners = new Set()
  return {
    open: false,
    addEventListener(type, listener) {
      if (type === "close") listeners.add(listener)
    },
    removeEventListener(type, listener) {
      if (type === "close") listeners.delete(listener)
    },
    showModal() {
      this.open = true
    },
    close() {
      this.open = false
      for (const listener of listeners) listener()
    },
  }
}

// The navbar's "Get started" renders the dialog without auto-opening it.
function controller({ showable }) {
  const instance = new OnboardingModalController()
  Object.assign(instance, {
    autoValue: false,
    showableValue: showable,
    onboardingUrlValue: "/settings/onboarding",
    hasDemoDataValue: false,
    hasModalTarget: true,
    modalTarget: dialog(),
  })
  instance.connect()
  return instance
}

test("closing the dialog opened from the navbar completes onboarding", () => {
  patches.length = 0
  const onboarding = controller({ showable: true })

  onboarding.modalTarget.showModal()
  onboarding.dismiss()

  assert.deepEqual(patches, [{ url: "/settings/onboarding", method: "PATCH" }])
})

test("a completed onboarding is not saved again", () => {
  patches.length = 0
  const onboarding = controller({ showable: false })

  onboarding.modalTarget.showModal()
  onboarding.dismiss()

  assert.deepEqual(patches, [])
})

test("a disconnected controller no longer saves on close", () => {
  patches.length = 0
  const onboarding = controller({ showable: true })

  onboarding.disconnect()
  onboarding.modalTarget.close()

  assert.deepEqual(patches, [])
})
