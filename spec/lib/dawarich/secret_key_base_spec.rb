# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Dawarich::SecretKeyBase do
  describe '.placeholder?' do
    it 'recognises the Compose default with and without its literal quotes' do
      expect(described_class.placeholder?('"CHANGE_ME"')).to be(true)
      expect(described_class.placeholder?('CHANGE_ME')).to be(true)
      expect(described_class.placeholder?(" 'CHANGE_ME' ")).to be(true)
    end

    it 'leaves a real secret and a missing one alone' do
      expect(described_class.placeholder?('a3f9c0de' * 16)).to be(false)
      expect(described_class.placeholder?(nil)).to be(false)
    end
  end

  describe '.volume?' do
    it 'is false for a directory on the same filesystem as its parent' do
      Dir.mktmpdir do |dir|
        storage = File.join(dir, 'storage')
        Dir.mkdir(storage)

        expect(described_class.volume?(storage)).to be(false)
      end
    end
  end

  describe '.read_or_create' do
    it 'creates a private random key once and returns it on every later boot' do
      Dir.mktmpdir do |dir|
        key = described_class.read_or_create(dir)
        path = File.join(dir, 'secret_key_base')

        expect(key).to match(/\A\h{128}\z/)
        expect(File.stat(path).mode & 0o777).to eq(0o600)
        expect(described_class.read_or_create(dir)).to eq(key)
        expect(Dir.children(dir)).to eq(['secret_key_base'])
      end
    end

    it 'keeps a key another container already wrote' do
      Dir.mktmpdir do |dir|
        existing = 'b' * 128
        File.write(File.join(dir, 'secret_key_base'), "#{existing}\n")

        expect(described_class.read_or_create(dir)).to eq(existing)
      end
    end

    it 'returns nil instead of failing the boot when the volume is not writable' do
      Dir.mktmpdir do |dir|
        File.chmod(0o500, dir)

        expect(described_class.read_or_create(dir)).to be_nil
      ensure
        File.chmod(0o700, dir)
      end
    end

    it 'refuses a truncated key file instead of replacing it' do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'secret_key_base'), 'short')

        expect { described_class.read_or_create(dir) }.to raise_error(/secret_key_base/)
      end
    end
  end

  describe '.legacy' do
    it 'is the current secret when no placeholder was replaced' do
      expect(described_class.legacy).to eq(Rails.application.secret_key_base)
    end

    it 'is the replaced placeholder after a rotation' do
      described_class.replaced = '"CHANGE_ME"'

      expect(described_class.legacy).to eq('"CHANGE_ME"')
    ensure
      described_class.replaced = nil
    end
  end
end
