# frozen_string_literal: true

require 'securerandom'

module Dawarich
  # docker/docker-compose.yml ships SECRET_KEY_BASE="CHANGE_ME" so an instance
  # starts without any setup. Anyone can sign sessions and tokens with a public
  # secret, so config/application.rb replaces the placeholder with a random key
  # kept on the storage volume.
  #
  # Data written under the placeholder stays readable: Active Record encryption
  # keeps deriving its keys from the raw env value, and readers of older data
  # (raw data archives, rich text attachments) use `.legacy`.
  module SecretKeyBase
    PLACEHOLDER = 'CHANGE_ME'
    # The values SECRET_KEY_BASE held under the placeholder; Compose keeps the quotes.
    PLACEHOLDER_VALUES = [PLACEHOLDER, %("#{PLACEHOLDER}"), %('#{PLACEHOLDER}')].freeze
    FILE_NAME = 'secret_key_base'

    class << self
      # The placeholder config/application.rb replaced, or nil.
      attr_accessor :replaced
    end

    module_function

    # Compose passes the default through with its quotes: '"CHANGE_ME"'.
    def placeholder?(value)
      value.to_s.strip.delete(%q("')) == PLACEHOLDER
    end

    # A key written into the container's own layer is gone after the next
    # image pull, which would log everyone out on every upgrade.
    def volume?(dir)
      File.directory?(dir) && File.stat(dir).dev != File.stat(File.dirname(dir)).dev
    end

    # nil when the key cannot be written: the instance then keeps booting on
    # the placeholder, as it did before.
    def read_or_create(dir)
      path = File.join(dir, FILE_NAME)
      return unless File.exist?(path) || create(path)

      key = File.read(path).strip
      return key if key.length >= 64

      raise "#{path} holds no valid key. Restore it from a backup, or delete it to generate a new one " \
            '(every user is signed out and must sign in again).'
    end

    # Web and an older separate Sidekiq container can boot at the same time.
    # Linking a finished temp file into place means a reader never sees a
    # half-written key and only the first key wins.
    def create(path)
      # Containers sharing the volume can have the same pid.
      tmp = "#{path}.#{Process.pid}.#{SecureRandom.hex(8)}.tmp"
      File.write(tmp, SecureRandom.hex(64), perm: 0o600)
      File.link(tmp, path)
      warn "⚠️ Dawarich generated a new SECRET_KEY_BASE in #{path}. If this shows on every start, " \
           'that path is not a persistent volume and every user is signed out each time.'
      true
    rescue Errno::EEXIST
      true
    rescue SystemCallError => e
      # A read-only volume, or a share without hard links (some SMB/FUSE mounts).
      warn "⚠️ Could not write #{path}: #{e.message}"
      false
    ensure
      File.delete(tmp) if tmp && File.exist?(tmp)
    end

    # The secret that signed and encrypted data before the placeholder was
    # replaced; the current secret when nothing was replaced.
    def legacy
      replaced || Rails.application.secret_key_base
    end
  end
end
