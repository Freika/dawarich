# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Dawarich::Application.env_or_dev_default' do
  def call_resolver(var, fallback)
    Dawarich::Application.env_or_dev_default(var, fallback)
  end

  let(:otp_vars) do
    %w[OTP_ENCRYPTION_PRIMARY_KEY
       OTP_ENCRYPTION_DETERMINISTIC_KEY
       OTP_ENCRYPTION_KEY_DERIVATION_SALT]
  end

  context 'in production' do
    before { allow(Rails.env).to receive(:production?).and_return(true) }

    context 'with SECRET_KEY_BASE present and the env var missing' do
      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('SECRET_KEY_BASE').and_return('a' * 64)
        allow(ENV).to receive(:[]).with('SECRET_KEY_BASE_DUMMY').and_return(nil)
      end

      it 'derives a non-empty key for each OTP variable' do
        otp_vars.each do |env_var|
          allow(ENV).to receive(:[]).with(env_var).and_return(nil)

          derived = call_resolver(env_var, 'unused')

          expect(derived).to be_a(String)
          expect(derived.length).to be >= 32
          expect(derived).not_to eq('unused')
        end
      end

      it 'derives different keys for different variables' do
        otp_vars.each { |v| allow(ENV).to receive(:[]).with(v).and_return(nil) }

        derived = otp_vars.map { |v| call_resolver(v, 'unused') }

        expect(derived.uniq.length).to eq(otp_vars.length)
      end

      it 'derives stable keys across calls' do
        allow(ENV).to receive(:[]).with('OTP_ENCRYPTION_PRIMARY_KEY').and_return(nil)

        first = call_resolver('OTP_ENCRYPTION_PRIMARY_KEY', 'unused')
        second = call_resolver('OTP_ENCRYPTION_PRIMARY_KEY', 'unused')

        expect(first).to eq(second)
      end

      it 'derives different keys for different SECRET_KEY_BASE values' do
        allow(ENV).to receive(:[]).with('OTP_ENCRYPTION_PRIMARY_KEY').and_return(nil)
        allow(ENV).to receive(:[]).with('SECRET_KEY_BASE').and_return('a' * 64)
        first = call_resolver('OTP_ENCRYPTION_PRIMARY_KEY', 'unused')

        allow(ENV).to receive(:[]).with('SECRET_KEY_BASE').and_return('b' * 64)
        second = call_resolver('OTP_ENCRYPTION_PRIMARY_KEY', 'unused')

        expect(first).not_to eq(second)
      end
    end

    context 'with SECRET_KEY_BASE absent and the env var missing' do
      it 'raises for each OTP variable' do
        otp_vars.each do |env_var|
          allow(ENV).to receive(:[]).and_call_original
          allow(ENV).to receive(:[]).with(env_var).and_return(nil)
          allow(ENV).to receive(:[]).with('SECRET_KEY_BASE').and_return(nil)
          allow(ENV).to receive(:[]).with('SECRET_KEY_BASE_DUMMY').and_return(nil)

          expect { call_resolver(env_var, 'unused') }
            .to raise_error(RuntimeError, /#{env_var} required in production/)
        end
      end
    end

    context 'when the env var is set' do
      it 'returns the env value (never the dev fallback or the derived value)' do
        otp_vars.each do |env_var|
          allow(ENV).to receive(:[]).and_call_original
          allow(ENV).to receive(:[]).with(env_var).and_return('prod-value')

          expect(call_resolver(env_var, 'dev-fallback')).to eq('prod-value')
        end
      end
    end

    context 'with SECRET_KEY_BASE_DUMMY set' do
      it 'returns the dev fallback (asset compilation path)' do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('OTP_ENCRYPTION_PRIMARY_KEY').and_return(nil)
        allow(ENV).to receive(:[]).with('SECRET_KEY_BASE_DUMMY').and_return('1')

        expect(call_resolver('OTP_ENCRYPTION_PRIMARY_KEY', 'dev-fallback')).to eq('dev-fallback')
      end
    end
  end

  context 'in development' do
    before { allow(Rails.env).to receive(:production?).and_return(false) }

    it 'falls back to the dev placeholder when the env var is missing' do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('OTP_ENCRYPTION_PRIMARY_KEY').and_return(nil)

      expect(call_resolver('OTP_ENCRYPTION_PRIMARY_KEY', 'dev-fallback')).to eq('dev-fallback')
    end

    it 'prefers the env value over the dev fallback when both are present' do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('OTP_ENCRYPTION_PRIMARY_KEY').and_return('explicit-value')

      expect(call_resolver('OTP_ENCRYPTION_PRIMARY_KEY', 'dev-fallback')).to eq('explicit-value')
    end
  end
end

RSpec.describe 'Dawarich::Application.placeholder_encryption_schemes' do
  # Encrypts the way production does when the encryption keys derive from
  # SECRET_KEY_BASE, through Rails' own key derivation.
  def encrypt_under(secret_key_base, text)
    config = ActiveRecord::Encryption.config
    original_salt = config.key_derivation_salt
    config.key_derivation_salt =
      Dawarich::Application.derive_encryption_key('OTP_ENCRYPTION_KEY_DERIVATION_SALT', secret_key_base)
    primary = Dawarich::Application.derive_encryption_key('OTP_ENCRYPTION_PRIMARY_KEY', secret_key_base)
    provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new(
      primary, key_generator: ActiveRecord::Encryption::KeyGenerator.new
    )
    ActiveRecord::Encryption::Encryptor.new.encrypt(text, key_provider: provider)
  ensure
    config.key_derivation_salt = original_salt
  end

  def decrypt_with_schemes(ciphertext)
    Dawarich::Application.placeholder_encryption_schemes.each do |scheme|
      return ActiveRecord::Encryption::Encryptor.new.decrypt(ciphertext, key_provider: scheme[:key_provider])
    rescue ActiveRecord::Encryption::Errors::Decryption
      next
    end
    nil
  end

  it 'reads columns encrypted while SECRET_KEY_BASE was the Compose placeholder, quoted or not' do
    expect(decrypt_with_schemes(encrypt_under('"CHANGE_ME"', 'otp secret'))).to eq('otp secret')
    expect(decrypt_with_schemes(encrypt_under('CHANGE_ME', 'otp secret'))).to eq('otp secret')
  end

  it 'reads nothing encrypted under another secret' do
    expect(decrypt_with_schemes(encrypt_under('a' * 64, 'otp secret'))).to be_nil
  end
end
