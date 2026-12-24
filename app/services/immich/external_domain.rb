# frozen_string_literal: true

# The address Immich is opened at in a browser, as its admin configured it
# ("External domain"). The connection URL may only resolve inside the server's
# network. Returns nil when there is none to use; links then lead to the
# connection URL. When Immich fails to answer, the known domain still stands.
class Immich::ExternalDomain
  include UrlValidatable

  PERMISSION = 'userConfig.read'
  # The key is refused, or Immich is older than 3.2 and has no such endpoint.
  UNAVAILABLE_CODES = [401, 403, 404].freeze

  def initialize(url, api_key, skip_ssl_verification: false, known: nil)
    @url = url
    @api_key = api_key
    @skip_ssl_verification = skip_ssl_verification
    @known = known
  end

  def call
    response = Integrations::Transport.request(
      :get, "#{@url}/api/config",
      headers: { 'x-api-key' => @api_key, 'accept' => 'application/json' },
      skip_ssl_verification: @skip_ssl_verification
    )
    return without_config(response.code.to_i) unless response.success?

    usable(external_domain(response.body))
  rescue *Photos::ConnectionErrors::HANDLED => e
    warn_about("could not be read: #{Photos::ConnectionErrors.describe(e)}")
    @known
  end

  private

  def external_domain(body)
    config = JSON.parse(body)
    server = config['server'] if config.is_a?(Hash)
    domain = server['externalDomain'] if server.is_a?(Hash)
    domain if domain.is_a?(String)
  end

  # Links append a path to it, so it can't carry a query or a fragment.
  def usable(domain)
    return if domain.blank?

    uri = validate_link_url!(domain)
    return domain.sub(%r{/+\z}, '') unless uri.query || uri.fragment

    warn_about('is not used: it has a query or a fragment')
  rescue UrlValidatable::BlockedUrlError => e
    warn_about("is not used: #{e.message}")
  end

  def without_config(code)
    reason = code == 403 ? "the API key has no #{PERMISSION} permission" : "Immich answered #{code}"
    warn_about("could not be read: #{reason}")
    @known unless UNAVAILABLE_CODES.include?(code)
  end

  def warn_about(problem)
    Rails.logger.warn("Immich external domain #{problem}")
    nil
  end
end
