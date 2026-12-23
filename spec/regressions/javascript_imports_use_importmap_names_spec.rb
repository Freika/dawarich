# frozen_string_literal: true

require 'rails_helper'

# A relative import resolves against the importing module's fingerprinted URL,
# so the browser requests the dependency without its digest and without .js:
# it is never cached and, on some setups, looks like a probe to a WAF (#4118).
# Every module the app ships imports its siblings by their importmap name.
RSpec.describe 'JavaScript imports' do
  let(:imports) do
    JSON.parse(Rails.application.importmap.to_json(resolver: ApplicationController.helpers)).fetch('imports')
  end
  let(:specifier) { /(?:\bfrom|\bimport)\s*\(?\s*["']([^"'\s]+)["']/ }
  let(:modules) { Rails.root.glob('app/javascript/**/*.{js,mjs}') }

  it 'never uses a relative path' do
    relative = modules.flat_map do |file|
      file.read.scan(specifier).flatten.grep(%r{\A\.\.?/})
          .map { |path| "#{file.relative_path_from(Rails.root)}: #{path}" }
    end

    expect(relative).to be_empty
  end

  it 'only names modules the import map serves' do
    unknown = modules.flat_map do |file|
      file.read.scan(specifier).flatten
          .reject { |name| imports.key?(name) }
          .map { |name| "#{file.relative_path_from(Rails.root)}: #{name}" }
    end

    expect(unknown).to be_empty
  end
end
