# frozen_string_literal: true

require 'ipaddr'

# The one reader of APPLICATION_HOSTS, a comma-separated list of host names,
# IP addresses and subnets. Required by config/application, so plain Ruby only.
module ApplicationHosts
  # Rails checks a subnet as an IPAddr; OmniAuth compares every entry that is
  # not a Regexp with casecmp?.
  class Subnet < IPAddr
    def casecmp?(host)
      include?(host.to_s)
    rescue IPAddr::Error
      false
    end
  end

  def self.for_rails(env = ENV)
    hosts = parse(env.fetch('APPLICATION_HOSTS', 'localhost'))
    hosts.each { |host| warn_malformed_subnet(host) if host.is_a?(String) && host.include?('/') }
  end

  # OmniAuth compares hosts without a port, and has no leading-dot entries, so
  # those become Rails' "this domain or a subdomain" as a Regexp.
  def self.for_omniauth(env = ENV)
    parse(env['APPLICATION_HOSTS']).reject { |host| host == '' }.map do |host|
      next host if host.is_a?(Subnet)

      name = host.sub(/\A(\[[^\]]+\]|[^:]+):\d+\z/, '\1')
      name.start_with?('.') ? /(?:[a-z0-9-]+\.)?#{Regexp.escape(name.delete_prefix('.'))}/i : name
    end
  end

  # A subnet cannot be the host of a link, so links use the first single host.
  def self.url_host(hosts)
    hosts.find { |host| host.is_a?(String) && !host.include?('/') } || 'localhost'
  end

  def self.parse(value)
    value.to_s.split(',').map(&:strip).map { |entry| entry.include?('/') ? parse_subnet(entry) : entry }
  end
  private_class_method :parse

  # A malformed subnet stays in the list as text, which matches no host.
  # Dropping it could leave the list empty, and Rails then allows every host.
  def self.parse_subnet(entry)
    Subnet.new(entry)
  rescue IPAddr::Error
    entry
  end
  private_class_method :parse_subnet

  def self.warn_malformed_subnet(entry)
    warn "[APPLICATION_HOSTS] Ignoring #{entry.inspect}: it is not a valid subnet. Use a host name or an IP address " \
         'without "https://" or a path, or a subnet such as 172.16.0.0/12.'
  end
  private_class_method :warn_malformed_subnet
end
