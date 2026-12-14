# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Points::RawData::Encryption do
  after { described_class.reset! }

  describe '.encrypt and .decrypt' do
    it 'round-trips binary data' do
      original = "test data with binary \x00\x01\xFF".b
      encrypted = described_class.encrypt(original)

      expect(encrypted).not_to eq(original)

      decrypted = described_class.decrypt(encrypted)
      expect(decrypted).to eq(original)
    end

    it 'round-trips gzip compressed data' do
      io = StringIO.new
      gz = Zlib::GzipWriter.new(io)
      gz.puts({ id: 1, raw_data: { lon: 13.4, lat: 52.5 } }.to_json)
      gz.close
      compressed = io.string.b

      encrypted = described_class.encrypt(compressed)
      decrypted = described_class.decrypt(encrypted)

      expect(decrypted).to eq(compressed)

      # Verify decompression still works
      result_io = StringIO.new(decrypted)
      result_gz = Zlib::GzipReader.new(result_io)
      parsed = JSON.parse(result_gz.readline)
      result_gz.close

      expect(parsed['id']).to eq(1)
      expect(parsed['raw_data']).to eq({ 'lon' => 13.4, 'lat' => 52.5 })
    end

    it 'raises on tampered data' do
      encrypted = described_class.encrypt('test data')
      tampered = encrypted.reverse

      expect { described_class.decrypt(tampered) }.to raise_error(StandardError)
    end

    it 'produces different ciphertext for the same plaintext' do
      plaintext = 'same data'
      encrypted1 = described_class.encrypt(plaintext)
      encrypted2 = described_class.encrypt(plaintext)

      # AES-GCM uses random nonces, so ciphertexts should differ
      expect(encrypted1).not_to eq(encrypted2)

      # But both should decrypt to the same plaintext
      expect(described_class.decrypt(encrypted1)).to eq(plaintext)
      expect(described_class.decrypt(encrypted2)).to eq(plaintext)
    end
  end

  describe 'ARCHIVE_ENCRYPTION_KEY' do
    around do |example|
      original = ENV.fetch('ARCHIVE_ENCRYPTION_KEY', nil)
      example.run
    ensure
      ENV['ARCHIVE_ENCRYPTION_KEY'] = original
    end

    it 'refuses to encrypt in production when the key is not set' do
      ENV['ARCHIVE_ENCRYPTION_KEY'] = nil
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))

      expect { described_class.encrypt('data') }.to raise_error(described_class::KeyNotConfigured)
    end

    it 'keeps archives written with the SECRET_KEY_BASE-derived key readable after a key is set' do
      ENV['ARCHIVE_ENCRYPTION_KEY'] = nil
      legacy = described_class.encrypt('legacy data')

      ENV['ARCHIVE_ENCRYPTION_KEY'] = 'a freshly generated key'
      described_class.reset!

      expect(described_class.decrypt(legacy)).to eq('legacy data')
      expect(described_class.decrypt(described_class.encrypt('new data'))).to eq('new data')
    end

    it 'keeps archives written under the Compose placeholder readable after SECRET_KEY_BASE is changed' do
      ENV['ARCHIVE_ENCRYPTION_KEY'] = nil
      allow(Rails.application).to receive(:secret_key_base).and_return('"CHANGE_ME"')
      legacy = described_class.encrypt('legacy data')

      allow(Rails.application).to receive(:secret_key_base).and_return('f' * 128)
      described_class.reset!

      expect(described_class.decrypt(legacy)).to eq('legacy data')
    end

    context 'when a placeholder SECRET_KEY_BASE was replaced by a generated key' do
      let!(:legacy) do
        ENV['ARCHIVE_ENCRYPTION_KEY'] = nil
        described_class.encrypt('legacy data')
      end

      before do
        Dawarich::SecretKeyBase.replaced = Rails.application.secret_key_base
        allow(Rails.application).to receive(:secret_key_base).and_return('f' * 128)
        described_class.reset!
      end

      after { Dawarich::SecretKeyBase.replaced = nil }

      it 'keeps archives written with the placeholder readable' do
        expect(described_class.decrypt(legacy)).to eq('legacy data')
      end

      it 'keeps them readable once ARCHIVE_ENCRYPTION_KEY is set' do
        ENV['ARCHIVE_ENCRYPTION_KEY'] = 'a freshly generated key'

        expect(described_class.decrypt(legacy)).to eq('legacy data')
      end
    end
  end

  describe '.decrypt_if_needed' do
    let(:plaintext_gzip) do
      io = StringIO.new
      gz = Zlib::GzipWriter.new(io)
      gz.puts({ id: 1, raw_data: { lon: 13.4 } }.to_json)
      gz.close
      io.string.b
    end

    context 'with format_version 1 (unencrypted) archive' do
      let(:archive) do
        instance_double(Points::RawDataArchive, metadata: { 'format_version' => 1, 'compression' => 'gzip' })
      end

      it 'returns content as-is without decrypting' do
        result = described_class.decrypt_if_needed(plaintext_gzip, archive)

        expect(result).to eq(plaintext_gzip)
      end

      it 'content remains valid gzip after passthrough' do
        result = described_class.decrypt_if_needed(plaintext_gzip, archive)

        gz = Zlib::GzipReader.new(StringIO.new(result))
        parsed = JSON.parse(gz.readline)
        gz.close

        expect(parsed['id']).to eq(1)
      end
    end

    context 'with format_version 2 (encrypted) archive' do
      let(:encrypted_content) { described_class.encrypt(plaintext_gzip) }
      let(:archive) do
        instance_double(Points::RawDataArchive, metadata: { 'format_version' => 2, 'encryption' => 'aes-256-gcm' })
      end

      it 'decrypts the content' do
        result = described_class.decrypt_if_needed(encrypted_content, archive)

        expect(result).to eq(plaintext_gzip)
      end
    end

    context 'with nil metadata' do
      let(:archive) { instance_double(Points::RawDataArchive, metadata: nil) }

      it 'returns content as-is' do
        result = described_class.decrypt_if_needed(plaintext_gzip, archive)

        expect(result).to eq(plaintext_gzip)
      end
    end
  end
end
