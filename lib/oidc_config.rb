# frozen_string_literal: true

module OidcConfig
  DEFAULT_AUTHORIZATION_ENDPOINT = '/authorize'
  DEFAULT_TOKEN_ENDPOINT = '/token'
  DEFAULT_USERINFO_ENDPOINT = '/userinfo'
  DEFAULT_PORT = 443
  DEFAULT_HTTP_PORT = 80
  PORT_RANGE = (1..65_535)
  DEFAULT_SCHEME = 'https'
  CALLBACK_PATH = '/users/auth/openid_connect/callback'
  LOOPBACK_HOST = /\A(?:localhost|127(?:\.\d+){3}|\[::1\])\z/i

  def self.enabled?(env = ENV)
    env['OIDC_CLIENT_ID'].to_s.strip != '' && (env['OIDC_CLIENT_SECRET'].to_s.strip != '' || pkce_enabled?(env))
  end

  def self.public_client?(env = ENV)
    env['OIDC_CLIENT_SECRET'].to_s.strip == '' && pkce_enabled?(env)
  end

  def self.build(env = ENV)
    return nil unless enabled?(env)

    config = {
      name: :openid_connect,
      scope: %i[openid email profile],
      response_type: :code,
      pkce: pkce_enabled?(env),
      client_options: {
        identifier: env['OIDC_CLIENT_ID'],
        secret: env['OIDC_CLIENT_SECRET'],
        redirect_uri: redirect_uri(env)
      }
    }

    config[:client_auth_method] = :none if public_client?(env)
    config[:setup] = redirect_uri_setup(env) unless env.key?('OIDC_REDIRECT_URI')

    issuer = normalize_issuer(env['OIDC_ISSUER'].to_s)

    config[:issuer] = issuer if issuer != ''

    if issuer != '' && env['OIDC_DISCOVERY'].to_s.strip.downcase != 'false'
      config[:discovery] = true
    elsif env['OIDC_HOST'].to_s.strip != ''
      config[:client_options].merge!(manual_endpoints(env))
      jwks_uri = env['OIDC_JWKS_URI'].to_s.strip
      config[:client_options][:jwks_uri] = jwks_uri unless jwks_uri.empty?
    end

    config
  end

  # Discovery expects the bare issuer; the gem appends the well-known path
  # itself. Configs pasting the full discovery URL would otherwise request a
  # doubled path and fail with an opaque NoMethodError. An issuer identifier
  # carries no fragment, so anything after "#" is a pasting artefact too.
  def self.normalize_issuer(issuer)
    normalized = issuer.strip
    fragment = normalized.slice!(/#.*\z/m)
    normalized = normalized.strip.sub(%r{/\.well-known/openid-configuration/?\z}, '')

    return normalized unless fragment.to_s.start_with?('#.well-known', '#/.well-known')

    normalized.sub(%r{\A([a-z][a-z0-9+.-]*://[^/]+)/\z}i, '\1')
  end

  def self.pkce_enabled?(env = ENV)
    env['OIDC_PKCE_ENABLED'].to_s.strip.downcase == 'true'
  end

  def self.redirect_uri(env)
    env.fetch('OIDC_REDIRECT_URI') do
      "#{env.fetch('APPLICATION_URL', 'http://localhost:3000')}#{CALLBACK_PATH}"
    end
  end
  private_class_method :redirect_uri

  # OmniAuth runs this before both phases. The session that holds the login's
  # state exists only on the host it started on, so the provider must send the
  # user back there. The host comes from the request and could be forged, so it
  # counts only when APPLICATION_HOSTS names it.
  def self.redirect_uri_setup(env)
    allowed = ActionDispatch::HostAuthorization::Permissions.new(ApplicationHosts.parse(env['APPLICATION_HOSTS']))
    configured_host = url_host(env['APPLICATION_URL'])

    lambda do |rack_env|
      request = ActionDispatch::Request.new(rack_env)
      next unless allowed.allows?(request.raw_host_with_port)
      next if configured_host && keep_configured_url?(request.host, configured_host)

      root = request.script_name.presence || Rails.application.config.relative_url_root
      # OmniAuth copies the strategy for every request, options included.
      rack_env['omniauth.strategy'].options.client_options.redirect_uri = "#{request.base_url}#{root}#{CALLBACK_PATH}"
    end
  end
  private_class_method :redirect_uri_setup

  # On its own host APPLICATION_URL already works, and knows the public scheme
  # and port better than a request behind a proxy. Loopback names are in the
  # Compose default of APPLICATION_HOSTS, so they do not override it either.
  def self.keep_configured_url?(host, configured_host)
    host.casecmp?(configured_host) || host.match?(LOOPBACK_HOST)
  end
  private_class_method :keep_configured_url?

  def self.url_host(url)
    URI.parse(url.to_s).host
  rescue URI::InvalidURIError
    nil
  end
  private_class_method :url_host

  def self.manual_endpoints(env)
    {
      host: env['OIDC_HOST'],
      scheme: env.fetch('OIDC_SCHEME', DEFAULT_SCHEME),
      port: parse_port(env['OIDC_PORT'], env.fetch('OIDC_SCHEME', DEFAULT_SCHEME)),
      authorization_endpoint: env.fetch('OIDC_AUTHORIZATION_ENDPOINT', DEFAULT_AUTHORIZATION_ENDPOINT),
      token_endpoint: env.fetch('OIDC_TOKEN_ENDPOINT', DEFAULT_TOKEN_ENDPOINT),
      userinfo_endpoint: env.fetch('OIDC_USERINFO_ENDPOINT', DEFAULT_USERINFO_ENDPOINT)
    }
  end
  private_class_method :manual_endpoints

  def self.parse_port(value, scheme)
    default = scheme.to_s.casecmp('http').zero? ? DEFAULT_HTTP_PORT : DEFAULT_PORT
    port_str = value.to_s.strip
    return default if port_str.empty?

    port = Integer(port_str, 10)
    return port if PORT_RANGE.cover?(port)

    warn_invalid_port(port_str, default)
  rescue ArgumentError
    warn_invalid_port(port_str, default)
  end
  private_class_method :parse_port

  def self.warn_invalid_port(port_str, default)
    Rails.logger.warn("OIDC: ignoring invalid OIDC_PORT=#{port_str.inspect}, using #{default}")
    default
  end
  private_class_method :warn_invalid_port
end
