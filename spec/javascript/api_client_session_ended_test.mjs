import assert from "node:assert/strict"
import test from "node:test"
import { Toast } from "maps_maplibre/components/toast"
import { ApiClient } from "maps_maplibre/services/api_client"

// The map's API calls ride on the sign-in session. Once it ends (signed out in
// another tab, expired), every call gets a 401; the user must learn to reload
// instead of seeing each layer fail silently.
function respondWith(t, status) {
  t.mock.method(globalThis, "fetch", async () => ({
    ok: false,
    status,
    statusText: "Failed",
  }))
  const notices = []
  t.mock.method(Toast, "retry", (message, label, callback) =>
    notices.push({ message, label, callback }),
  )
  return notices
}

test("a failure other than 401 does not claim the session ended", async (t) => {
  const notices = respondWith(t, 500)

  await assert.rejects(new ApiClient().deleteVisit(3))

  assert.equal(notices.length, 0)
})

test("a 401 offers a reload once, however many calls fail", async (t) => {
  const notices = respondWith(t, 401)
  const api = new ApiClient()

  await assert.rejects(api.deleteVisit(3))
  await assert.rejects(api.fetchNotes({ start_at: "a", end_at: "b" }))

  assert.equal(notices.length, 1)
  assert.equal(typeof notices[0].callback, "function")
})
