# frozen_string_literal: true

require 'rails_helper'
require 'uri'

RSpec.describe 'Map module fingerprinted imports', type: :request do
  let(:origin) { 'http://127.0.0.1:63871' }
  let(:imports) do
    JSON.parse(Rails.application.importmap.to_json(resolver: ApplicationController.helpers)).fetch('imports')
  end

  {
    'controllers/maps/maplibre/date_range' => ['DateManager', 'controllers/maps/maplibre/date_manager'],
    'maps_maplibre/utils/day_route_collections' => ['RouteSegmenter', 'maps_maplibre/utils/route_segmenter']
  }.each do |importer, (export_name, dependency)|
    it "loads #{dependency} through its fingerprinted importmap URL" do
      get imports.fetch(importer)

      expect(response).to have_http_status(:ok)
      specifier = response.body[/import\s*\{\s*#{export_name}\s*\}\s*from\s*["']([^"']+)["']/, 1]
      expect(specifier).to be_present

      importer_url = URI.join(origin, imports.fetch(importer)).to_s
      expected_url = URI.join(origin, imports.fetch(dependency)).to_s
      expect(expected_url).to match(%r{/assets/.+-[0-9a-f]+\.js\z})

      # Browsers resolve relative specifiers against the importing asset URL.
      # Bare specifiers use the import map. URL keys can also be mapped.
      resolved_url = if specifier.start_with?('./', '../', '/')
                       url = URI.join(importer_url, specifier).to_s
                       imports.fetch(url, url)
                     else
                       URI.join(origin, imports.fetch(specifier)).to_s
                     end

      expect(resolved_url).to eq(expected_url),
                             "#{importer} imports #{specifier.inspect}, requesting #{resolved_url} instead of #{expected_url}"
    end
  end
end
