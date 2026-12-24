# frozen_string_literal: true

Rails.application.configure do
  # Measure the proposed policy before enforcing it. Rails preserves explicit
  # policies on the API key page and embeddable achievement cards.
  config.content_security_policy_report_only = true
  config.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
  config.content_security_policy_nonce_directives = %w[script-src]

  config.content_security_policy do |policy|
    policy.default_src :self
    policy.base_uri :self
    policy.object_src :none
    policy.frame_ancestors :self
    policy.script_src :self
    # MapLibre fetches vector tiles, sprites and glyphs even on a default install.
    policy.connect_src :self, 'https://tyles.dwri.xyz', 'https://protomaps.github.io',
                       'https://tiles.mapterhorn.com', 'https://wms.ngi.be', 'https://tiles.versatiles.org',
                       'https://global.imagery.hotosm.org', 'https://tiles.imagery.hotosm.org',
                       'https://s3.amazonaws.com/oin-hotosm-prod/global-data.pmtiles',
                       'https://basemap.nationalmap.gov', 'https://cyberjapandata.gsi.go.jp', 'https://www.ign.es'
    policy.style_src :self, :unsafe_inline
    policy.font_src :self, :data
    policy.img_src :self, :data, :blob, :https
    policy.worker_src :self, :blob
    policy.report_uri lambda {
      # Rails evaluates dynamic directives on the controller, or the request for Rack responses.
      req = respond_to?(:request) ? request : self
      root = req.script_name.presence || Rails.application.config.relative_url_root
      "#{root.to_s.delete_suffix('/')}/csp-reports"
    }
  end
end
