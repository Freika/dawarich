// Hands a Rybbit custom event to the analytics-event controller, which waits
// for the deferred Rybbit script and sends it once.
export function queueAnalyticsEvent(name, props = {}) {
  const signal = document.createElement("div")
  signal.hidden = true
  signal.dataset.controller = "analytics-event"
  signal.dataset.analyticsEventNameValue = name
  signal.dataset.analyticsEventPropsValue = JSON.stringify(props)
  document.body.appendChild(signal)
}
