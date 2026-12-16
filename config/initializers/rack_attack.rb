# frozen_string_literal: true

# Per-plan API rate limiting using rack-attack with Redis backend.
# Self-hosted instances are exempt from rate limiting entirely.
# Cloud plans: Lite = 200 req/hr, Pro = 1,000 req/hr.
# Points creation endpoints: 10,000 req/hr (all plans, including self-hosted).

Rack::Attack.cache.store = ActiveSupport::Cache::RedisCacheStore.new(
  url: ENV['REDIS_URL'],
  db: ENV.fetch('RACK_ATTACK_REDIS_DB', '3').to_i # dbs 0-2 are reserved for app caching, sidekiq and ws.
)

def bearer_token(header)
  return nil if header.blank?

  match = header.match(/\ABearer\s+(\S+)\z/i)
  match && match[1]
end

# Rack::Attack runs ahead of the middleware that turns a malformed body into a
# 400, so an unparseable request would otherwise escape these throttles as a 500.
# Fall back to the query string, which parses independently of the body.
UNPARSEABLE_BODY_ERRORS = [
  Rack::Multipart::Error,
  Rack::Multipart::EmptyContentError,
  Rack::Multipart::MissingInputError,
  Rack::Multipart::BoundaryTooLongError,
  Rack::Multipart::MultipartPartLimitError,
  Rack::Multipart::MultipartTotalPartLimitError,
  Rack::QueryParser::ParamsTooDeepError,
  Rack::QueryParser::InvalidParameterError,
  Rack::QueryParser::ParameterTypeError,
  Rack::QueryParser::QueryLimitError,
  EOFError
].freeze

# Login and OTP bodies are a few hundred bytes; anything larger is never a
# legitimate client and is rejected before any throttle reads the body.
MAX_JSON_BODY_BYTES = 16.kilobytes
WEB_JSON_BODY_THROTTLED_PATHS = %w[/users/sign_in].freeze
API_JSON_BODY_THROTTLED_PATHS = %w[/api/v1/auth/login /api/v1/auth/otp_challenge].freeze

# Cheap params access: query string + form-encoded body only. rack-attack runs
# on Rack::Request, whose #params (GET.merge(POST)) parses only
# application/x-www-form-urlencoded and multipart/form-data bodies — it never
# parses application/json (ActionDispatch::ParamsParser does that later in the
# stack). Use safe_body_params for throttles that key on a field sent in a JSON
# request body, otherwise the discriminator returns nil for JSON clients and
# the throttle is silently bypassed. Deliberately not logged: a malformed-body
# flood would flood the log with it.
def safe_params(request)
  request.params
rescue *UNPARSEABLE_BODY_ERRORS
  safe_query(request)
end

# Like safe_params, but also parses an application/json body, which Rack::Request
# ignores. Required for throttles keyed on a JSON body field (API login email,
# OTP challenge token): rack-attack runs before ActionDispatch::ParamsParser, so
# the JSON body must be read and parsed here. The body is rewound and the parsed
# result memoised on env so multiple throttles in one request share a single
# read and the controller still sees the body. Query-string keys win over body
# keys, matching ActionDispatch::Request#parameters, so the throttle keys on the
# same value the controller authenticates.
def safe_body_params(request)
  body = json_request?(request) ? parsed_json_body(request) : safe_form_body(request)

  body.merge(safe_query(request))
rescue *UNPARSEABLE_BODY_ERRORS
  safe_query(request)
end

# Form-encoded body only (Rack::Request#POST); never the query string, so the
# caller can apply query-wins precedence itself.
def safe_form_body(request)
  request.POST
rescue *UNPARSEABLE_BODY_ERRORS
  {}
end

# The query string can be malformed on its own; a throttle must not raise here.
def safe_query(request)
  request.GET
rescue *UNPARSEABLE_BODY_ERRORS
  {}
end

# Rails parses every registered :json synonym (text/x-json, application/jsonrequest)
# with the JSON parser, so the throttle must accept the same set or a one-header
# swap bypasses it again. A malformed Content-Type raises out of Mime::Type, and
# Rails would reject that request anyway, so treat it as not-JSON rather than
# letting an unauthenticated header crash the throttle.
def json_request?(request)
  return false if request.media_type.blank?

  Mime::Type.lookup(request.media_type).symbol == :json
rescue Mime::Type::InvalidMimeType, ArgumentError
  false
end

# Reads at most MAX_JSON_BODY_BYTES + 1 so a flood of oversized bodies cannot
# buffer unbounded input; anything longer is handed to the size blocklist.
# Rewinds so downstream middleware and the controller still see the body, and
# memoises the parsed Hash on env because several throttles run per request
# and the body is a stream that can only be consumed once.
def parsed_json_body(request)
  request.env['rack.attack.json_body'] ||=
    begin
      body = request.body
      raw = body.read(MAX_JSON_BODY_BYTES + 1)
      body.rewind if body.respond_to?(:rewind)
      raw.to_s.bytesize > MAX_JSON_BODY_BYTES ? {} : parse_json_body(raw)
    end
end

# Always returns a Hash: a JSON array/scalar body has no string-key lookup, so
# it is treated the same as an unparseable body (fall back to the query string).
def parse_json_body(raw)
  return {} if raw.blank?

  JSON.parse(raw).then { |parsed| parsed.is_a?(Hash) ? parsed : {} }
rescue JSON::ParserError
  {}
end

# The size guard must cover exactly the paths whose per-email/per-token throttle
# is live: the web sign-in throttle runs everywhere, the API ones are exempt on
# self-hosted, so an oversized body there was never going to be counted anyway.
def json_body_throttled_path?(request)
  return false unless request.post?

  path = throttle_path(request)
  return true if WEB_JSON_BODY_THROTTLED_PATHS.include?(path)

  API_JSON_BODY_THROTTLED_PATHS.include?(path) && !DawarichSettings.self_hosted?
end

# Rails routes accept an optional (.:format) suffix, while Rack sees the raw
# path before routing. Share counters across formats without matching child paths.
def throttle_path(request)
  request.path.sub(%r{\.[^/.]+\z}, '')
end

def request_api_key(request)
  # safe_body_params parses+rewinds a JSON body, so an api_key sent there is
  # throttled like one in the query string or Authorization header (the controller
  # authenticates from the JSON body, so the throttle must see it too).
  safe_params(request)['api_key'] ||
    bearer_token(request.get_header('HTTP_AUTHORIZATION')) ||
    safe_body_params(request)['api_key']
end

# Who a per-user throttle counts against: the API key a client sends or, for
# the web app (which sends no key), the user its sign-in session names. The
# prefixes keep the two apart, so an api_key spelled like a session identity
# cannot drain that user's budget.
def request_api_identity(request)
  api_key = request_api_key(request)
  return "key:#{api_key}" if api_key.present?

  user_id = session_user_id(request)
  "user:#{user_id}" if user_id
end

# Devise keeps the signed-in user in the session as [[id], salt]. The cookie
# session and Warden run ahead of Rack::Attack, so this costs no query.
def session_user_id(request)
  key = request.env['rack.session']&.[]('warden.user.user.key')
  return key.dig(0, 0) if key.is_a?(Array) && key.first.is_a?(Array)

  remembered_user_id(request)
end

# Devise's remember-me cookie signs in a browser whose session holds no user
# yet, so it counts as that user too. The cookie is signed and stores
# [[id], token, generated_at].
def remembered_user_id(request)
  return unless request.cookies.key?('remember_user_token')
  # Signed cookies need the app's key generator, which Rails puts in env; a
  # bare Rack env (no app config) has none, and a throttle must not raise.
  return unless request.env['action_dispatch.key_generator']

  value = ActionDispatch::Request.new(request.env).cookie_jar.signed['remember_user_token']
  value.dig(0, 0) if value.is_a?(Array) && value.first.is_a?(Array)
end

# The plan behind an identity, cached briefly. Key and session plans live in
# separate cache namespaces (User#invalidate_plan_rate_limit_cache evicts both).
def request_api_plan(identity)
  kind, value = identity.split(':', 2)
  session = kind == 'user'
  cache_key = session ? "rack_attack/session_plan/#{value}" : "rack_attack/plan/#{value}"

  Rails.cache.fetch(cache_key, expires_in: 2.minutes) do
    user = session ? User.find_by(id: value) : User.find_by(api_key: value)
    user&.effective_plan&.to_s
  end
end

# Disabled in the test environment so request specs aren't throttled by
# accumulated counters across examples (login throttle is 5/min by IP,
# 20/min by email — easy to trip when many specs hit /users/sign_in).
# `spec/requests/api/v1/rate_limiting_spec.rb` re-enables it locally to
# exercise the throttling behavior.
Rack::Attack.enabled = false if Rails.env.test?

# Configurable per-plan limits. Override in tests via Rack::Attack.api_rate_limits=
class Rack::Attack
  class << self
    attr_accessor :api_rate_limits, :shared_links_viewer_limit, :tiles_limit, :tiles_burst_limit
  end
  self.api_rate_limits = { 'lite' => 200, 'pro' => 1_000, 'family' => 1_000 }
  self.shared_links_viewer_limit = 120
  # Vector tiles fetch in bursts (10–30 per pan) and TWO sources (points,
  # tracks) share this key — sized for ~250 uncached pans/hr with both
  # sources on.
  self.tiles_limit = 10_000
  # Short-window companion: pans and rapid zooms with both sources fit
  # easily; sustained hammering of the DB-heaviest endpoints does not.
  self.tiles_burst_limit = 600
end

# Dynamic per-user rate limiting keyed by API key or web session.
# Execution order: rack-attack evaluates the discriminator block first (which sets
# the per-user limit in req.env), then evaluates the limit proc (which reads it).
Rack::Attack.throttle('api/token',
                      limit: proc { |req| req.env['rack.attack.api_rate_limit'] || 1_000 },
                      period: 1.hour) do |req|
  next unless req.path.start_with?('/api/')
  # Tiles burst 10–30 requests per map pan and would burn this quota in
  # minutes; they run on their own api/tiles throttle below.
  next if req.path.start_with?('/api/v1/tiles/')
  # Shared-link reads belong to the link, not to whoever is signed in; they
  # run on the per-IP shared_links/viewer throttle.
  next if req.path.start_with?('/api/v1/shared/')
  next if DawarichSettings.self_hosted?

  identity = request_api_identity(req)
  next if identity.blank?

  user_plan = request_api_plan(identity)
  next if user_plan.nil?

  req.env['rack.attack.api_rate_limit'] = Rack::Attack.api_rate_limits[user_plan] || 1_000
  identity
end

# Vector tile requests, exempted from api/token above. Keyed by caller —
# no plan lookup, no DB query; browser caching absorbs most repeats anyway.
Rack::Attack.throttle('api/tiles',
                      limit: proc { Rack::Attack.tiles_limit },
                      period: 1.hour) do |req|
  next unless req.path.start_with?('/api/v1/tiles/')
  next if DawarichSettings.self_hosted?

  identity = request_api_identity(req)
  next if identity.blank?

  "tiles:#{identity}"
end

Rack::Attack.throttle('api/tiles_burst',
                      limit: proc { Rack::Attack.tiles_burst_limit },
                      period: 30.seconds) do |req|
  next unless req.path.start_with?('/api/v1/tiles/')
  next if DawarichSettings.self_hosted?

  identity = request_api_identity(req)
  next if identity.blank?

  "tiles_burst:#{identity}"
end

# Points creation rate limit: 10,000 req/hr per API key or web session.
# Only applies to cloud instances.
POINTS_CREATION_PATHS = %w[
  /api/v1/points
  /api/v1/owntracks/points
  /api/v1/overland/batches
].freeze

Rack::Attack.throttle('api/points_creation', limit: 10_000, period: 1.hour) do |req|
  next unless req.post? && POINTS_CREATION_PATHS.include?(throttle_path(req))
  next if DawarichSettings.self_hosted?

  identity = request_api_identity(req)
  next if identity.blank?

  "points_creation:#{identity}"
end

# Heavy-recompute endpoints that fan out into multi-hour Sidekiq work
# (track regeneration, monthly stats, yearly digests, anomaly re-evaluation).
# 5/hr per caller on top of the base api/token throttle, since one
# request can saturate the :default queue for hours.
HEAVY_RECOMPUTE_PATHS = %w[
  /api/v1/recalculations
  /api/v1/points/reapply_anomaly_filter
].freeze

Rack::Attack.throttle('api/heavy_recompute', limit: 5, period: 1.hour) do |req|
  next unless req.post? && HEAVY_RECOMPUTE_PATHS.include?(throttle_path(req))
  next if DawarichSettings.self_hosted?

  identity = request_api_identity(req)
  next if identity.blank?

  "heavy_recompute:#{identity}"
end

# Bodies on the sign-in and OTP endpoints are a few hundred bytes; anything
# larger is never a legitimate client, and letting it through would leave the
# per-email throttle with nothing to key on.
Rack::Attack.blocklist('api/auth/oversized_json_body') do |req|
  json_body_throttled_path?(req) && json_request?(req) && req.content_length.to_i > MAX_JSON_BODY_BYTES
end

# Login brute-force protection: 5 attempts per email per minute, 20 per IP per
# minute. Each per-IP throttle is declared before its per-email sibling so a
# flooding IP is rejected before the per-email throttle reads and parses the
# request body.
Rack::Attack.throttle('logins/ip', limit: 20, period: 1.minute) do |req|
  next unless throttle_path(req) == '/users/sign_in' && req.post?

  req.ip
end

Rack::Attack.throttle('logins/email', limit: 5, period: 1.minute) do |req|
  next unless throttle_path(req) == '/users/sign_in' && req.post?

  user = safe_body_params(req)['user']
  next unless user.is_a?(Hash)

  user['email']&.to_s&.downcase&.strip
end

# Mobile login API — same brute-force protection as the web sign-in endpoint.
# Mirrors the limits above because the threat model is identical: an attacker
# grinding passwords against /api/v1/auth/login would otherwise bypass the
# Devise web throttles entirely.
Rack::Attack.throttle('logins/api_ip', limit: 20, period: 1.minute) do |req|
  next if DawarichSettings.self_hosted?
  next unless throttle_path(req) == '/api/v1/auth/login' && req.post?

  req.ip
end

Rack::Attack.throttle('logins/api_email', limit: 5, period: 1.minute) do |req|
  next if DawarichSettings.self_hosted?
  next unless throttle_path(req) == '/api/v1/auth/login' && req.post?

  safe_body_params(req)['email']&.to_s&.downcase&.strip
end

Rack::Attack.throttle('signups/api_ip_burst', limit: 5, period: 1.minute) do |req|
  next if DawarichSettings.self_hosted?

  req.ip if throttle_path(req) == '/api/v1/auth/register' && req.post?
end

Rack::Attack.throttle('signups/api_ip_hourly', limit: 20, period: 1.hour) do |req|
  next if DawarichSettings.self_hosted?

  req.ip if throttle_path(req) == '/api/v1/auth/register' && req.post?
end

Rack::Attack.throttle('oauth/token_exchange', limit: 30, period: 1.minute) do |req|
  next if DawarichSettings.self_hosted?
  next unless req.post?
  next unless ['/api/v1/auth/apple', '/api/v1/auth/google'].include?(throttle_path(req))

  req.ip
end

Rack::Attack.throttle('apple_web_callback_per_ip', limit: 20, period: 1.minute) do |req|
  next if DawarichSettings.self_hosted?
  next unless throttle_path(req) == '/users/auth/apple/callback' && req.post?

  req.ip
end

Rack::Attack.throttle('users/exist', limit: 600, period: 1.hour) do |req|
  next if DawarichSettings.self_hosted?
  next unless throttle_path(req) == '/api/v1/users/exist' && req.post?

  secret = req.get_header('HTTP_X_WEBHOOK_SECRET').to_s
  Digest::SHA256.hexdigest(secret)[0, 32] if secret.present?
end

# Brute-force protection on OTP verification. The legacy IP throttle is kept as
# defense-in-depth and declared first, so a flooding IP is rejected before the
# per-token throttle reads the body.
Rack::Attack.throttle('api/auth/otp_challenge', limit: 5, period: 15.minutes) do |req|
  next if DawarichSettings.self_hosted?

  req.ip if throttle_path(req) == '/api/v1/auth/otp_challenge' && req.post?
end

# Key this one on SHA256(challenge_token) so that an attacker cannot simply
# rotate source IPs to multiply their TOTP guessing budget.
Rack::Attack.throttle('api/auth/otp_challenge_token', limit: 5, period: 15.minutes) do |req|
  next if DawarichSettings.self_hosted?

  if throttle_path(req) == '/api/v1/auth/otp_challenge' && req.post?
    token = safe_body_params(req)['challenge_token'].to_s
    Digest::SHA256.hexdigest(token)[0, 32] if token.present?
  end
end

Rack::Attack.throttle('users/otp_challenge_session', limit: 5, period: 15.minutes) do |req|
  next unless throttle_path(req) == '/users/otp_challenge' && req.post?

  session_id = req.env['rack.session']&.[](:otp_user_id)
  session_id || req.ip
end

Rack::Attack.throttle('users/otp_challenge_ip', limit: 20, period: 15.minutes) do |req|
  req.ip if throttle_path(req) == '/users/otp_challenge' && req.post?
end

Rack::Attack.throttle('auth/account_link_challenge_session', limit: 5, period: 15.minutes) do |req|
  next unless throttle_path(req) == '/auth/account_link/challenge' && req.post?

  pending = req.env['rack.session']&.[](:pending_oauth_link)
  pending.is_a?(Hash) ? pending['user_id'] : req.ip
end

Rack::Attack.throttle('auth/account_link_challenge_ip', limit: 20, period: 15.minutes) do |req|
  req.ip if throttle_path(req) == '/auth/account_link/challenge' && req.post?
end

# 2FA management (disable / confirm / backup_codes) brute-force protection.
# Keyed on the caller (API key or web session) so an attacker holding either
# can't grind on TOTP codes to disable 2FA.
SENSITIVE_2FA_PATHS = %w[
  /api/v1/users/me/two_factor
  /api/v1/users/me/two_factor/setup
  /api/v1/users/me/two_factor/confirm
  /api/v1/users/me/two_factor/backup_codes
].to_set.freeze

Rack::Attack.throttle('api/users/two_factor_sensitive', limit: 5, period: 15.minutes) do |req|
  next if DawarichSettings.self_hosted?
  next unless req.post? || req.delete?
  next unless SENSITIVE_2FA_PATHS.include?(throttle_path(req))

  identity = request_api_identity(req)
  next if identity.blank?

  "two_factor_sensitive:#{identity}"
end

Rack::Attack.throttle('csp-reports/ip', limit: 120, period: 1.minute) do |req|
  next if DawarichSettings.self_hosted?

  req.ip if req.post? && req.path_info.delete_suffix('/') == '/csp-reports'
end

Rack::Attack.throttle('trial/welcome', limit: 30, period: 1.minute) do |req|
  next unless throttle_path(req) == '/trial/welcome' && req.get?

  req.ip
end

Rack::Attack.throttle('signups/ip_burst', limit: 5, period: 1.minute) do |req|
  next unless throttle_path(req) == '/users' && req.post?

  req.ip
end

Rack::Attack.throttle('signups/ip_hourly', limit: 20, period: 1.hour) do |req|
  next unless throttle_path(req) == '/users' && req.post?

  req.ip
end

# Flipper admin UI: 30 req / 5 min per IP. The UI sits behind admin auth, but
# limit hammering so an attacker (or buggy client) can't brute-force or scrape it.
Rack::Attack.throttle('admin/flipper', limit: 30, period: 5.minutes) do |req|
  next if DawarichSettings.self_hosted?

  req.ip if req.path.start_with?('/admin/flipper')
end

# Shared-link viewer + public shared API: anonymous traffic, no API key.
# Per-IP throttle protects against runaway crawlers / bots on cloud. Self-hosted
# instances serve their own public pages with no quota.
Rack::Attack.throttle('shared_links/viewer',
                      limit: proc { Rack::Attack.shared_links_viewer_limit },
                      period: 1.minute) do |req|
  next if DawarichSettings.self_hosted?

  req.ip if req.path.match?(%r{\A/s/[^/]+\z}) || req.path.start_with?('/api/v1/shared/')
end

# Anonymous share WebSocket upgrades (/cable?share_id=...), keyed on IP. Matched
# only when share_id is present so authenticated multi-tab users are unaffected.
Rack::Attack.throttle('shared_links/cable',
                      limit: proc { Rack::Attack.shared_links_viewer_limit },
                      period: 1.minute) do |req|
  next if DawarichSettings.self_hosted?

  req.ip if throttle_path(req) == '/cable' && safe_params(req)['share_id'].present?
end

# Magic-phrase unlock attempts: 5 per (IP, link) per 5 minutes.
Rack::Attack.throttle('shared_links/unlock', limit: 5, period: 5.minutes) do |req|
  if req.post? && (match = throttle_path(req).match(%r{\A/s/([^/]+)/unlock\z}))
    "#{req.ip}:#{match[1]}"
  end
end

# Unauthenticated tools/signup-handoff endpoint: 60 uploads/hour per IP.
# Prevents abuse of the public pending-import surface (no API key required,
# accepts up to 100MB files).
Rack::Attack.throttle('api/v1/imports/pending CREATE', limit: 60, period: 1.hour) do |req|
  req.ip if req.post? && req.path.start_with?('/api/v1/imports/pending')
end

# Companion throttle for the signup claim path that consumes ?import_ticket=.
Rack::Attack.throttle('imports/claim attempts', limit: 30, period: 1.hour) do |req|
  req.ip if req.get? && req.path.start_with?('/users/sign_up') && safe_params(req)['import_ticket'].present?
end

# The oversized-JSON-body guard answers in the same JSON envelope the mobile
# client already parses; any other blocklist added later keeps the plain 403.
Rack::Attack.blocklisted_responder = lambda do |request|
  next [403, { 'Content-Type' => 'text/plain' }, ["Forbidden\n"]] unless
    request.env['rack.attack.matched'] == 'api/auth/oversized_json_body'

  body = { error: 'payload_too_large', message: 'Request body is too large.' }.to_json
  [413, { 'Content-Type' => 'application/json', 'Cache-Control' => 'no-store' }, [body]]
end

Rack::Attack.throttled_responder = lambda do |request|
  match_data = request.env['rack.attack.match_data'] || {}
  now = Time.current
  period = match_data[:period] || 3600

  headers = {
    'Content-Type' => 'application/json',
    # 429s must never be cached — tiles are the dominant throttled URL shape
    # and a heuristically-cached rejection would outlive the throttle window.
    'Cache-Control' => 'no-store',
    'Retry-After' => (period - (now.to_i % period)).to_s
  }

  body = {
    error: 'rate_limit_exceeded',
    message: 'API rate limit exceeded. Please wait before making more requests.',
    upgrade_url: "#{MANAGER_URL}/pricing"
  }.to_json

  [429, headers, [body]]
end
