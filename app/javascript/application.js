// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails

import "@rails/actioncable"
import "controllers"
import "@hotwired/turbo-rails"

import "./channels"

// Turbo disables the submit button of a form it submits. A form with data-turbo="false" submits
// natively, so its data-disable-with button is disabled here against a double submit, as rails-ujs
// did, and enabled again when the browser restores the page from the back-forward cache.
const labelProperty = (button) =>
  button instanceof HTMLInputElement ? "value" : "textContent"

document.addEventListener("submit", (event) => {
  const { target: form, submitter } = event
  if (event.defaultPrevented || !submitter?.hasAttribute("data-disable-with"))
    return
  if (
    !form.closest('[data-turbo="false"]') &&
    !submitter.closest('[data-turbo="false"]')
  )
    return

  // Wait until the browser has read the submitter's name and value into the request.
  setTimeout(() => {
    const property = labelProperty(submitter)
    submitter.dataset.enableWith = submitter[property]
    if (submitter.dataset.disableWith)
      submitter[property] = submitter.dataset.disableWith
    submitter.disabled = true
  })
})

window.addEventListener("pageshow", (event) => {
  if (!event.persisted) return
  document.querySelectorAll("[data-enable-with]").forEach((button) => {
    button[labelProperty(button)] = button.dataset.enableWith
    delete button.dataset.enableWith
    button.disabled = false
  })
})
