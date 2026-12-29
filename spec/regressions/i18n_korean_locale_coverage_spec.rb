# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Korean I18n locale coverage' do
  def placeholder_pattern
    /%\{[^}]+\}|%<[^>]+>[#0\- +]*\d*(?:\.\d+)?[a-zA-Z]|%%/
  end

  def flatten(value, path = [], result = {})
    case value
    when Hash
      value.each { |key, child| flatten(child, path + [key], result) }
    when Array
      value.each_with_index { |child, index| flatten(child, path + [index], result) }
    else
      result[path] = value
    end

    result
  end

  def placeholders(text)
    text.scan(placeholder_pattern).sort
  end

  english_sources = Dir[Rails.root.join('config/locales/{en,*.en}.yml')].map { |path| Pathname(path) }
  pairs = english_sources.map do |english_path|
    [english_path, english_path.sub(%r{(/|\.)en\.yml\z}) { "#{Regexp.last_match(1)}ko.yml" }]
  end
  # import_download.yml keeps every language in one file.
  mixed = Rails.root.join('config/locales/import_download.yml')
  pairs << [mixed, mixed]

  pairs.each do |english_path, korean_path|
    it "covers every key and interpolation in #{english_path.basename}" do
      english = flatten(YAML.safe_load_file(english_path, aliases: true).fetch('en'))
      korean = flatten(YAML.safe_load_file(korean_path, aliases: true).fetch('ko'))
      mismatches = english.keys.select do |path|
        english.fetch(path).is_a?(String) && korean[path].is_a?(String) &&
          placeholders(english.fetch(path)) != placeholders(korean.fetch(path))
      end

      expect((english.keys - korean.keys).map { |path| path.join('.') }).to be_empty
      expect(mismatches.map { |path| path.join('.') }).to be_empty
    end
  end

  it 'loads Korean translations through Rails' do
    expect(I18n.available_locales).to include(:ko)

    I18n.with_locale(:ko) do
      expect(I18n.t('imports.download.back')).to eq('가져오기 목록으로')
      expect(Trip.human_attribute_name(:started_at)).to eq('시작 시각')
    end
  end
end
