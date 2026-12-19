# frozen_string_literal: true

require_relative 'boot'

require 'rails/all'

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

require_relative '../lib/application_hosts'
require_relative '../lib/dawarich/secret_key_base'

module Dawarich
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1
    config.active_record.enumerate_columns_in_select_statements = true

    # The 8.1 default, :json_allow_marshal, Marshal-loads any signed message
    # that looks like Marshal, so a known SECRET_KEY_BASE becomes code
    # execution. Messages have been written as JSON since 7.1 defaults.
    config.active_support.message_serializer = :json

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks rubocop perf])

    # No ActiveStorage variants are used anywhere (attachments are data files
    # and pre-rendered poster images), so no image processor is installed.
    config.active_storage.variant_processor = :disabled

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    config.time_zone = ENV.fetch('TIME_ZONE', 'Europe/Berlin')
    config.i18n.available_locales = %i[en de es fr pl ca zh ru ar]
    config.i18n.default_locale = :en
    # config.eager_load_paths << Rails.root.join("extras")

    # Don't generate system test files.
    config.generators.system_tests = nil
    config.generators do |g|
      g.test_framework :rspec, fixture: false
      g.view_specs false
      g.routing_specs false
      g.helper_specs false
    end

    config.active_job.queue_adapter = :sidekiq
    config.active_job.log_arguments = false

    config.action_mailer.preview_paths << Rails.root.join('spec/mailers/previews').to_s

    # Replace the public Compose placeholder with a key generated on the
    # storage volume. ENV keeps the placeholder on purpose: the Active Record
    # encryption keys below still derive from it, so encrypted columns and
    # 2FA secrets stay readable.
    if Rails.env.production? && !ENV['SECRET_KEY_BASE_DUMMY'] &&
       Dawarich::SecretKeyBase.placeholder?(ENV['SECRET_KEY_BASE'])
      storage = config.root.join('storage').to_s
      key = Dawarich::SecretKeyBase.volume?(storage) && Dawarich::SecretKeyBase.read_or_create(storage)

      if key
        config.secret_key_base = key
        Dawarich::SecretKeyBase.replaced = ENV['SECRET_KEY_BASE']
        warn '⚠️ SECRET_KEY_BASE is still the default CHANGE_ME and should be changed. Until then Dawarich uses ' \
             "the key it generated in #{storage}/secret_key_base, but 2FA secrets and integration credentials " \
             'stay encrypted with keys derived from the public default. Set SECRET_KEY_BASE to the contents of ' \
             'that file (for example: docker exec dawarich_app cat /var/app/storage/secret_key_base): ' \
             'everything stays readable and nobody is signed out.'
      else
        warn '⚠️ SECRET_KEY_BASE is still the default CHANGE_ME and must be changed, but no generated key ' \
             "could be kept in #{storage}. Mount a writable volume at that path."
      end
    end

    # Reads `var` from ENV. Missing + production → raise. Missing + non-production
    # (or SECRET_KEY_BASE_DUMMY set during asset precompile) → returns the supplied
    # dev-only fallback (never appropriate for runtime production).
    #
    # Class-level so it's usable during Rails configuration before initializers run.
    def self.env_or_dev_default(var, dev_default)
      return ENV[var] if ENV[var]
      return dev_default if !Rails.env.production? || ENV['SECRET_KEY_BASE_DUMMY']

      secret = ENV['SECRET_KEY_BASE']
      return derive_encryption_key(var, secret) if secret

      raise "#{var} required in production"
    end

    def self.derive_encryption_key(var, secret)
      ActiveSupport::KeyGenerator
        .new(secret, iterations: 1000)
        .generate_key("dawarich/encryption/#{var}", 32)
        .unpack1('H*')
    end

    # Keys an instance used while SECRET_KEY_BASE was the Compose placeholder, so
    # columns and 2FA secrets encrypted then stay readable after it is changed.
    def self.placeholder_encryption_schemes
      digest = config.active_record.encryption.hash_digest_class || OpenSSL::Digest::SHA1

      Dawarich::SecretKeyBase::PLACEHOLDER_VALUES.map do |secret|
        primary = derive_encryption_key('OTP_ENCRYPTION_PRIMARY_KEY', secret)
        salt = derive_encryption_key('OTP_ENCRYPTION_KEY_DERIVATION_SALT', secret)
        key = ActiveSupport::KeyGenerator.new(primary, hash_digest_class: digest).generate_key(salt, 32)
        { key_provider: ActiveRecord::Encryption::KeyProvider.new(ActiveRecord::Encryption::Key.new(key)) }
      end
    end

    config.active_record.encryption.primary_key =
      env_or_dev_default('OTP_ENCRYPTION_PRIMARY_KEY', 'dawarich-dev-primary-key-not-for-production')
    config.active_record.encryption.deterministic_key =
      env_or_dev_default('OTP_ENCRYPTION_DETERMINISTIC_KEY', 'dawarich-dev-deterministic-not-for-prod')
    config.active_record.encryption.key_derivation_salt =
      env_or_dev_default('OTP_ENCRYPTION_KEY_DERIVATION_SALT', 'dawarich-dev-salt-not-for-production')
    if Rails.env.production? && !ENV['SECRET_KEY_BASE_DUMMY']
      config.active_record.encryption.previous = placeholder_encryption_schemes
    end
  end
end
