# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Arabic I18n locale coverage' do
  PLURAL_KEYS = %w[zero one two few many other].freeze
  COUNT_PLACEHOLDERS = %w[%{count} %{formatted_count}].freeze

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

  def locale_pairs
    Dir[Rails.root.join('config/locales/*.en.yml')].map do |english_path|
      [english_path, english_path.sub(/\.en\.yml\z/, '.ar.yml')]
    end << [Rails.root.join('config/locales/en.yml').to_s, Rails.root.join('config/locales/ar.yml').to_s]
  end

  def non_count_placeholders(text)
    text.scan(placeholder_pattern).sort - COUNT_PLACEHOLDERS
  end

  it 'ships an Arabic file for every English file' do
    locale_pairs.each { |_english, arabic| expect(File.exist?(arabic)).to be(true), "missing #{arabic}" }
  end

  it 'covers every key, plural form and interpolation of the English files' do
    problems = []

    locale_pairs.each do |english_path, arabic_path|
      english = flatten(YAML.safe_load_file(english_path, aliases: true).fetch('en'))
      arabic = flatten(YAML.safe_load_file(arabic_path, aliases: true).fetch('ar'))

      siblings = english.keys.group_by { |path| path[0..-2] }
      plural_group = lambda do |parent|
        keys = siblings.fetch(parent, []).map { |path| path.last.to_s }
        keys.include?('other') && (keys - PLURAL_KEYS).empty?
      end

      english.each do |path, text|
        label = "#{File.basename(arabic_path)}: #{path.join('.')}"
        translated = arabic[path]
        # English plural groups come as `one`/`other`; Arabic needs all six forms.
        if %w[one other].include?(path.last.to_s) && text.is_a?(String) && plural_group.call(path[0..-2])
          PLURAL_KEYS.each do |form|
            form_text = arabic[path[0..-2] + [form]]
            problems << "#{label} missing form #{form}" if form_text.nil?
            next unless form_text.is_a?(String)

            problems << "#{label} #{form} placeholders" if non_count_placeholders(form_text) != non_count_placeholders(text)
            if %w[few many other].include?(form) && COUNT_PLACEHOLDERS.any? { |p| text.include?(p) } &&
               COUNT_PLACEHOLDERS.none? { |p| form_text.include?(p) }
              problems << "#{label} #{form} lacks the count"
            end
          end
          next
        end

        if translated.nil?
          problems << "#{label} missing"
        elsif !text.instance_of?(translated.class)
          problems << "#{label} type"
        elsif text.is_a?(String) && translated.scan(placeholder_pattern).sort != text.scan(placeholder_pattern).sort
          problems << "#{label} placeholders"
        end
      end
    end

    expect(problems).to be_empty
  end

  it 'loads Arabic translations and localized date names through Rails' do
    expect(I18n.available_locales).to include(:ar)

    I18n.with_locale(:ar) do
      expect(I18n.t('language_name')).to eq('العربية')
      expect(I18n.l(Date.new(2026, 8, 5), format: :month_name)).to eq('أغسطس')
      expect(I18n.l(Date.new(2026, 8, 5), format: :medium)).to eq('5 أغسطس 2026')
    end
  end
end
