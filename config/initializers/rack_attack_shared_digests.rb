# frozen_string_literal: true

Rack::Attack.throttle('shared_digests/png', limit: 60, period: 1.minute) do |req|
  next if DawarichSettings.self_hosted?

  req.ip if throttle_path(req).match?(%r{\A/shared/digest/[^/]+/(?:og|story)(?:\.[^/]+)?/?\z})
end
