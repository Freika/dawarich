# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Russian I18n locale coverage' do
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

  # Russian "one" also covers 21, 31, ..., so its one form names the count even
  # where the English one form does not.
  def placeholders(path, text)
    found = text.scan(placeholder_pattern).sort
    %w[one other].include?(path.last.to_s) ? found - ['%{count}'] : found # rubocop:disable Style/FormatStringToken
  end

  def plural_groups(value, path = [], result = [])
    return result unless value.is_a?(Hash)

    if value.key?('other') && value.keys.all? { |key| %w[zero one other].include?(key) } && value.values.all?(String)
      result << path
    else
      value.each { |key, child| plural_groups(child, path + [key], result) }
    end

    result
  end

  english_sources = Dir[Rails.root.join('config/locales/{en,*.en}.yml')].map { |path| Pathname(path) }
  pairs = english_sources.map do |english_path|
    [english_path, english_path.sub(%r{(/|\.)en\.yml\z}) { "#{Regexp.last_match(1)}ru.yml" }]
  end
  # import_download.yml keeps every language in one file.
  mixed = Rails.root.join('config/locales/import_download.yml')
  pairs << [mixed, mixed]

  pairs.each do |english_path, russian_path|
    it "covers every key, plural form and interpolation in #{english_path.basename}" do
      english_tree = YAML.safe_load_file(english_path, aliases: true).fetch('en')
      english = flatten(english_tree)
      russian = flatten(YAML.safe_load_file(russian_path, aliases: true).fetch('ru'))
      missing = english.keys - russian.keys
      groups = plural_groups(english_tree)
      missing_forms = groups.reject { |path| russian.key?(path + ['few']) && russian.key?(path + ['many']) }
      form_mismatches = groups.product(%w[few many]).filter_map do |path, form|
        text = russian[path + [form]]
        next unless text.is_a?(String)

        expected = placeholders(path + ['other'], english.fetch(path + ['other']))
        (path + [form]).join('.') if placeholders(path + ['other'], text) != expected
      end
      type_mismatches = english.keys.select do |path|
        russian.key?(path) && !english.fetch(path).instance_of?(russian.fetch(path).class)
      end
      placeholder_mismatches = english.keys.select do |path|
        english.fetch(path).is_a?(String) && russian[path].is_a?(String) &&
          placeholders(path, english.fetch(path)) != placeholders(path, russian.fetch(path))
      end

      expect(missing.map { |path| path.join('.') }).to be_empty
      expect(missing_forms.map { |path| path.join('.') }).to be_empty
      expect(form_mismatches).to be_empty
      expect(type_mismatches.map { |path| path.join('.') }).to be_empty
      expect(placeholder_mismatches.map { |path| path.join('.') }).to be_empty
    end
  end

  it 'loads Russian translations through Rails' do
    expect(I18n.available_locales).to include(:ru)

    I18n.with_locale(:ru) do
      expect(I18n.t('javascript.map_controls.add_visit')).to eq('Добавить посещение')
      expect(I18n.t('date_time_preferences.clock_12h', time: '3:05', meridiem: 'PM')).to eq('3:05 PM')
      expect(I18n.l(Date.new(2026, 12, 5), format: :long)).to eq('5 дек 2026')
      expect(I18n.l(Time.utc(2026, 12, 5, 15, 7), format: :long_with_time)).to eq('5 дек 2026, 15:07')
      expect(I18n.l(Date.new(2026, 12, 5), format: :month_year)).to eq('Декабрь 2026')
      expect(I18n.l(Date.new(2026, 12, 5), format: :day_year)).to eq('5 дек 2026')
    end
  end
end
