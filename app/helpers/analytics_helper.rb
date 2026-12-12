# frozen_string_literal: true

module AnalyticsHelper
  # Rybbit sends each page's title. These pages put a trip or place name, or
  # an email address, in it, so the script tracks nothing there.
  RYBBIT_SKIP_PATTERNS = ['/trips/**', '/places/**', '/settings/users/**'].freeze

  # Rybbit 2.8 records a click on an external link as an outbound event with
  # its full URL, so checkout links stay internal (/trial/upgrade) and name the
  # destination without its token. Turbo is off because the redirect leaves
  # the app, and so no hover prefetch mints a token.
  def checkout_link_data(user)
    return { turbo: false } if user.pending_payment?

    { turbo: false, rybbit_event: 'checkout_started', rybbit_prop_destination: "#{MANAGER_URL}/auth/dawarich" }
  end

  # A hidden element that sends one Rybbit event from the browser, so it joins
  # the visitor's session. Only for a Cloud user who allowed analytics.
  def analytics_event_tag(name, props = {})
    return unless current_user&.analytics_tracked?

    tag.div(hidden: true, data: { controller: 'analytics-event', analytics_event_name_value: name,
                                  analytics_event_props_value: props.to_json })
  end

  # The Rybbit script, for a Cloud user who allowed analytics. The consent
  # meta tag makes Turbo reload the page when the choice changes elsewhere.
  def product_analytics_head_tags
    return if DawarichSettings.self_hosted?

    consent = tag.meta(name: 'product-analytics-consent', content: current_user&.product_analytics_consent.to_s,
                       data: { turbo_track: 'reload' })
    return consent unless current_user&.analytics_tracked?

    script = tag.script(src: "#{Rybbit::HOST}/api/script.js", defer: true,
                        data: { site_id: Rybbit::SITE_ID, skip_patterns: RYBBIT_SKIP_PATTERNS.to_json })
    safe_join([consent, script])
  end

  # Events a controller queued for the next page, e.g. after a redirect.
  # Reading them clears them, so each is rendered once.
  def queued_analytics_event_tags
    events = session.delete(:analytics_events)
    return if events.blank?

    safe_join(events.map { |event| analytics_event_tag(event['name'], event['props']) })
  end
end
