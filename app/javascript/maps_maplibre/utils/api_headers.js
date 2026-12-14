/**
 * Headers for the web app's own calls to /api/v1. The browser's sign-in
 * session authenticates them, so no API key is sent; writes must also carry
 * the page's CSRF token or the server treats them as unauthenticated.
 */
export function apiHeaders(extra = {}) {
  return {
    "Content-Type": "application/json",
    "X-CSRF-Token": csrfToken(),
    ...extra,
  }
}

export function csrfToken() {
  return (
    globalThis.document?.querySelector('meta[name="csrf-token"]')?.content ?? ""
  )
}
