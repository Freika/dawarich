# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Wrapped locale parity' do
  def leaf_keys(hash, prefix = nil)
    hash.flat_map do |key, value|
      path = [prefix, key].compact.join('.')
      value.is_a?(Hash) ? leaf_keys(value, path) : [path]
    end
  end

  def wrapped_keys(locale)
    leaf_keys(YAML.load_file(Rails.root.join("config/locales/wrapped.#{locale}.yml")).fetch(locale))
  end

  %w[de es fr pl ca zh ru ar].each do |locale|
    it "#{locale} has every Wrapped key" do
      expect(wrapped_keys('en') - wrapped_keys(locale)).to be_empty
    end
  end
end
