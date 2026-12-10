import { Controller } from "@hotwired/stimulus"

// Rybbit keeps its visitor and user IDs in localStorage. A browser whose
// user has not allowed analytics must not keep them, including IDs stored
// before the app asked for consent.
const RYBBIT_KEYS = ["rybbit-visitor-id", "rybbit-user-id"]

export default class extends Controller {
  connect() {
    try {
      for (const key of RYBBIT_KEYS) localStorage.removeItem(key)
    } catch {
      // Storage can be unavailable; then there is nothing to clear.
    }
  }
}
