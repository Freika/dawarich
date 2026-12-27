# frozen_string_literal: true

# Validates user-supplied integration URLs (Immich, Photoprism, AirTrail,
# TeslaMate, TREK). Catches SSRF attempts and configuration mistakes.
#
# Two tiers of strictness, chosen at request time from DawarichSettings:
#
# - **Cloud (dawarich.app)** runs the full blocklist. Cloud users have no
#   legitimate reason to point Dawarich at RFC1918, CGNAT, loopback, or
#   ULA addresses; outbound traffic should always go to a routable public
#   address.
#
# - **Self-hosted** allows the typical homelab targets — RFC1918,
#   loopback, IPv6 ULA, etc. — because hitting `http://immich.lan/` or
#   `http://immich-server:2283` (Docker DNS) is the *normal* case. We
#   still apply the always-blocked tier (cloud metadata, multicast,
#   reserved, all-zero, link-local) and the basic well-formedness checks
#   so a fat-fingered `gopher://` or `http://169.254.169.254/` is still
#   caught.
#
# The check runs twice: when a URL is saved, and again on every outbound
# request inside Integrations::Transport, which then connects to the address
# it just validated. A DNS answer that changes between the two (rebinding)
# therefore cannot move the request into a blocked range.
module UrlValidatable
  extend ActiveSupport::Concern

  class BlockedUrlError < StandardError; end

  # Blocked everywhere. Nothing in this list is a legitimate integration
  # target on either deployment topology.
  ALWAYS_BLOCKED_RANGES = [
    IPAddr.new('0.0.0.0/8'),           # invalid / "this network"
    IPAddr.new('::/128'),              # IPv6 unspecified (routes to localhost on connect)
    IPAddr.new('169.254.169.254/32'),  # cloud metadata (AWS / GCP / OpenStack)
    IPAddr.new('fd00:ec2::254/128'),   # AWS instance metadata over IPv6
    IPAddr.new('224.0.0.0/4'),         # IPv4 multicast
    IPAddr.new('240.0.0.0/4'),         # IPv4 reserved
    IPAddr.new('fe80::/10'),           # IPv6 link-local (no scope-id support in URL form)
    IPAddr.new('ff00::/8'),            # IPv6 multicast
    IPAddr.new('2001::/32')            # Teredo: tunnels to an obfuscated IPv4 host
  ].freeze

  # Where an IPv6 address carries an IPv4 one: [first bit, length] pieces
  # counted from the left. RFC 6052 skips bits 64–71 and places the IPv4
  # address by the NAT64 prefix length.
  RFC6052_IPV4_LAYOUTS = {
    48 => [[48, 16], [72, 16]],
    56 => [[56, 8], [72, 24]],
    64 => [[72, 32]],
    96 => [[96, 32]]
  }.freeze

  # IPv6 prefixes that carry an IPv4 address, with every place it can sit. A
  # NAT64 gateway or 6to4 relay delivers traffic to the embedded IPv4 host,
  # so each candidate is checked against the IPv4 ranges too.
  EMBEDDED_IPV4_PREFIXES = {
    IPAddr.new('64:ff9b::/96') => [RFC6052_IPV4_LAYOUTS[96]], # NAT64 well-known prefix
    # NAT64 local-use prefix: an operator may use any /48–/96 inside it.
    IPAddr.new('64:ff9b:1::/48') => RFC6052_IPV4_LAYOUTS.values,
    IPAddr.new('2002::/16') => [[[16, 32]]] # 6to4
  }.freeze

  # Additional ranges blocked on cloud only. Self-hosters routinely point
  # at these (Docker bridge networks, LAN, loopback, Tailscale CGNAT,
  # container host-gateway link-local).
  CLOUD_ONLY_BLOCKED_RANGES = [
    IPAddr.new('10.0.0.0/8'),      # RFC1918
    IPAddr.new('100.64.0.0/10'),   # CGNAT (Tailscale uses this)
    IPAddr.new('127.0.0.0/8'),     # IPv4 loopback
    IPAddr.new('169.254.0.0/16'),  # IPv4 link-local (podman/pasta host-gateway)
    IPAddr.new('172.16.0.0/12'),   # RFC1918
    IPAddr.new('192.0.0.0/24'),    # IETF protocol assignments
    IPAddr.new('192.168.0.0/16'),  # RFC1918
    IPAddr.new('198.18.0.0/15'),   # benchmark
    IPAddr.new('::1/128'),         # IPv6 loopback
    IPAddr.new('fc00::/7')         # IPv6 ULA
  ].freeze

  private

  def validate_integration_url!(url, allow_private: DawarichSettings.self_hosted?,
                                allow_credentials: DawarichSettings.self_hosted?)
    resolve_integration_url!(url, allow_private:, allow_credentials:)
  end

  # First validated address, for callers that only need one.
  def resolve_integration_url!(url, **options)
    resolve_integration_addresses!(url, **options)&.first
  end

  # Every address the host resolves to, all checked against the blocklist.
  # A caller that pins the connection can try them in order.
  def resolve_integration_addresses!(url, allow_private: DawarichSettings.self_hosted?,
                                     allow_credentials: DawarichSettings.self_hosted?)
    return if url.blank?

    uri = URI.parse(url)
    unless %w[http https].include?(uri.scheme)
      raise BlockedUrlError, I18n.t('services.concerns.url_validatable.invalid_scheme', scheme: uri.scheme)
    end
    raise BlockedUrlError, I18n.t('services.concerns.url_validatable.host_required') if uri.host.blank?

    # Cloud refuses URLs that embed credentials. Self-hosters legitimately
    # use http://user:pass@host — homelab Immich behind nginx basic-auth
    # is a real config we don't want to break.
    if uri.userinfo.present? && !allow_credentials
      raise BlockedUrlError, I18n.t('services.concerns.url_validatable.embedded_credentials')
    end

    # #native unwraps IPv4-mapped and IPv4-compatible IPv6 addresses, which
    # would otherwise clear every IPv4 range below: IPAddr#include? is false
    # across address families while the OS still routes to the bare IPv4 host.
    addresses = Addrinfo.getaddrinfo(uri.hostname, nil, nil, :STREAM)
                        .map { |info| IPAddr.new(info.ip_address).native }.uniq
    raise SocketError if addresses.empty?

    blocked = addresses.find do |ip|
      [ip, *embedded_ipv4(ip)].any? { |candidate| blocked_address?(candidate, allow_private:) }
    end
    if blocked
      Rails.logger.warn("Integration URL #{uri.host} resolves to blocked address #{blocked}")
      raise BlockedUrlError, I18n.t('services.concerns.url_validatable.blocked_address')
    end
    addresses.map(&:to_s)
  rescue URI::InvalidURIError
    raise BlockedUrlError, I18n.t('services.concerns.url_validatable.invalid_format')
  rescue SocketError
    raise BlockedUrlError, I18n.t('services.concerns.url_validatable.unresolvable_host', host: uri.host)
  end

  def blocked_address?(ip, allow_private:)
    blocked_ranges(allow_private:).any? { |range| range.include?(ip) }
  end

  def embedded_ipv4(ip)
    return [] unless ip.ipv6?

    layouts = EMBEDDED_IPV4_PREFIXES.find { |prefix, _| prefix.include?(ip) }&.last || []
    layouts.map { |pieces| IPAddr.new(ipv6_bits(ip.to_i, pieces), Socket::AF_INET) }
  end

  def ipv6_bits(value, pieces)
    pieces.reduce(0) do |bits, (first, length)|
      (bits << length) | ((value >> (128 - first - length)) & ((1 << length) - 1))
    end
  end

  def blocked_ranges(allow_private: DawarichSettings.self_hosted?)
    if allow_private
      ALWAYS_BLOCKED_RANGES
    else
      ALWAYS_BLOCKED_RANGES + CLOUD_ONLY_BLOCKED_RANGES
    end
  end
end
