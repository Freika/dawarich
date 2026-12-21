# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Achievements::RegionSilhouettes do
  let(:bavaria) { 'MULTIPOLYGON (((11.0 48.0, 11.0 49.0, 12.0 49.0, 12.0 48.0, 11.0 48.0)))' }

  def multipolygon(*boxes)
    rings = boxes.map do |xmin, ymin, xmax, ymax|
      "((#{xmin} #{ymin}, #{xmin} #{ymax}, #{xmax} #{ymax}, #{xmax} #{ymin}, #{xmin} #{ymin}))"
    end
    "MULTIPOLYGON (#{rings.join(', ')})"
  end

  describe 'building outlines' do
    before { create(:region, code: 'DE-BY', geom: bavaria) }

    it 'returns a path and a viewbox for a known code' do
      shapes = described_class.new(level: :subdivision, codes: %w[DE-BY]).call

      expect(shapes['DE-BY'][:path]).to be_present
      expect(shapes['DE-BY'][:viewbox].split.size).to eq(4)
    end

    it 'cuts disputed areas out of the outline' do
      create(:disputed_area, geom: 'POLYGON ((11.0 48.0, 11.0 49.0, 11.5 49.0, 11.5 48.0, 11.0 48.0))')

      shapes = described_class.new(level: :subdivision, codes: %w[DE-BY]).call

      xmin, ymin, width, height = shapes['DE-BY'][:viewbox].split.map(&:to_f)

      expect(xmin).to be_within(0.01).of(11.5)
      expect(width).to be_within(0.01).of(0.5)
      expect([ymin, height]).to eq([-49.0, 1.0])
    end

    it 'leaves no sliver where the disputed area boundary misses the outline by metres' do
      create(:disputed_area, geom: 'POLYGON ((11.0005 48.0, 11.0005 49.0, 11.5 49.0, 11.5 48.0, 11.0005 48.0))')

      shapes = described_class.new(level: :subdivision, codes: %w[DE-BY]).call

      expect(shapes['DE-BY'][:viewbox].split.map(&:to_f).first).to be > 11.4
    end

    it 'drops fragments the cut leaves stranded inside a disputed area' do
      create(:disputed_area, geom: 'POLYGON ((11.0 48.0, 11.0 49.0, 11.5 49.0, 11.5 48.0, 11.0 48.0), ' \
                                   '(11.2 48.5, 11.21 48.5, 11.21 48.51, 11.2 48.51, 11.2 48.5))')

      shapes = described_class.new(level: :subdivision, codes: %w[DE-BY]).call

      expect(shapes['DE-BY'][:viewbox].split.map(&:to_f).first).to be > 11.4
    end

    it 'cuts disputed areas out of a self-intersecting outline without failing' do
      Region.find_by!(code: 'DE-BY').update_columns(
        geom: 'MULTIPOLYGON (((11.0 48.0, 12.0 49.0, 12.0 48.0, 11.0 49.0, 11.0 48.0)))'
      )
      create(:disputed_area, geom: 'POLYGON ((11.0 48.0, 11.0 49.0, 11.3 49.0, 11.3 48.0, 11.0 48.0))')

      shapes = described_class.new(level: :subdivision, codes: %w[DE-BY]).call

      expect(shapes['DE-BY'][:path]).to be_present
    end

    it 'negates the y axis so the viewbox matches SVG orientation' do
      shapes = described_class.new(level: :subdivision, codes: %w[DE-BY]).call

      expect(shapes['DE-BY'][:viewbox].split.map(&:to_f)).to eq([11.0, -49.0, 1.0, 1.0])
    end

    it 'omits a code with no stored geometry' do
      expect(described_class.new(level: :subdivision, codes: %w[DE-XX]).call).to eq({})
    end

    it 'returns nothing for an unknown level' do
      expect(described_class.new(level: :planet, codes: %w[DE-BY]).call).to eq({})
    end
  end

  describe 'subdivision artwork' do
    it 'draws a detailed Berlin without updating the geometry used to award visits' do
      data = JSON.parse(File.read(Rails.root.join('lib/assets/admin1_world.geojson')))
      berlin = data['features'].find { |f| f.dig('properties', 'iso_3166_2') == 'DE-BE' }
      geom = ApplicationRecord.connection.quote(berlin.fetch('geometry').to_json)
      polygon = ApplicationRecord.connection.select_value("SELECT ST_AsText(ST_Multi(ST_GeomFromGeoJSON(#{geom})))")
      region = create(:region, code: 'DE-BE', geom: polygon)
      original = region.geom.as_text

      shape = described_class.new(level: :subdivision, codes: ['DE-BE']).call.fetch('DE-BE')

      expect(shape[:path].scan(/-?\d+\.\d+/).size).to be > 150
      expect(region.reload.geom.as_text).to eq(original)
    end
  end

  describe 'caching' do
    before { create(:region, code: 'DE-BY', geom: bavaria) }

    it 'serves a repeat lookup without touching the geometry row' do
      described_class.new(level: :subdivision, codes: %w[DE-BY]).call
      Region.delete_all

      shapes = described_class.new(level: :subdivision, codes: %w[DE-BY]).call

      expect(shapes['DE-BY'][:path]).to be_present
    end

    it 'does not re-query a code already known to have no geometry' do
      described_class.new(level: :subdivision, codes: %w[DE-XX]).call
      create(:region, code: 'DE-XX', geom: bavaria)

      expect(described_class.new(level: :subdivision, codes: %w[DE-XX]).call).to eq({})
    end
  end

  describe 'card framing' do
    {
      country: {
        'FR' => [[-5, 43, 8, 51], [-54, 2, -51, 6]],
        'PT' => [[-9, 37, -6.5, 42], [-31, 37, -25, 40]],
        'NO' => [[5, 58, 31, 71], [3, -55, 4, -54], [15, 76, 25, 80]],
        'NL' => [[3.5, 51, 7, 53.5], [-69, 12, -68, 13]],
        'ES' => [[-9, 36, 3, 44], [-18, 27, -13, 29]],
        'CL' => [[-75.5, -55.5, -66.5, -17.5], [-109.5, -27.25, -109.25, -27]]
      },
      subdivision: {
        'CL-VS' => [[-72, -34, -70, -32], [-109.5, -27.25, -109.25, -27]],
        'MX-COL' => [[-104.5, 18.5, -103.5, 19.5], [-111, 18.75, -110.75, 19]]
      }
    }.each do |level, framed|
      framed.each do |code, boxes|
        it "frames #{code}'s mainland without changing its stored overseas boundaries" do
          record = if level == :country
                     create(:country, iso_a2: code, geom: multipolygon(*boxes))
                   else
                     create(:region, code: code, geom: multipolygon(*boxes))
                   end
          original = record.geom.as_text

          shape = described_class.new(level: level, codes: [code]).call.fetch(code)

          xmin, ymin, xmax, ymax = boxes.first
          expect(shape[:viewbox].split.map(&:to_f)).to eq([xmin, -ymax, xmax - xmin, ymax - ymin])
          expect(record.reload.geom.as_text).to eq(original)
        end
      end
    end

    it 'frames the mainland even when an overseas territory has its own row with the same code' do
      create(:country, iso_a2: 'FR', geom: multipolygon([-5, 43, 8, 51]))
      create(:country, iso_a2: 'FR', geom: multipolygon([-54, 2, -51, 6]))

      shape = described_class.new(level: :country, codes: ['FR']).call.fetch('FR')

      expect(shape[:viewbox].split.map(&:to_f)).to eq([-5, -51, 13, 8])
    end

    it 'keeps Northern Ireland and Great Britain in frame without the bases on Cyprus' do
      create(:country, iso_a2: 'GB', geom: multipolygon([-8, 54, -6, 55], [-5, 50, 1, 59]))
      create(:country, iso_a2: 'GB', geom: multipolygon([32, 34, 33, 35]))

      shape = described_class.new(level: :country, codes: ['GB']).call.fetch('GB')

      expect(shape[:viewbox].split.map(&:to_f)).to eq([-8, -59, 9, 9])
      expect(shape[:path].scan(/M/).size).to eq(2)
    end

    it 'keeps both sides of an antimeridian country together without a world-wide bounding box' do
      create(:country, iso_a2: 'RU', geom: multipolygon([30, 50, 179, 70], [-180, 60, -170, 70]))

      shape = described_class.new(level: :country, codes: ['RU']).call.fetch('RU')

      expect(shape[:viewbox].split.map(&:to_f)[2]).to be < 200
      expect(shape[:path].scan(/M/).size).to eq(2)
    end

    it 'retains Corsica and the Balearics beside their mainland polygons' do
      create(:country, iso_a2: 'FR', geom: multipolygon([-5, 43, 8, 51], [8.5, 41.5, 9.5, 43]))
      create(:country, iso_a2: 'ES', geom: multipolygon([-9, 36, 3, 44], [3.5, 39, 4, 40]))

      shapes = described_class.new(level: :country, codes: %w[FR ES]).call

      expect(shapes.values.map { |shape| shape[:path].scan(/M/).size }).to eq([2, 2])
    end

    it 'does not discard islands or separate land masses of other countries' do
      create(:country, iso_a2: 'ID', geom: multipolygon([95, -5, 105, 5], [130, -8, 141, -3]))

      shape = described_class.new(level: :country, codes: ['ID']).call.fetch('ID')

      expect(shape[:viewbox].split.map(&:to_f)).to eq([95, -5, 46, 13])
      expect(shape[:path].scan(/M/).size).to eq(2)
    end
  end

  describe '.collection' do
    it 'frames Benelux around Europe while preserving overseas membership and geometry' do
      netherlands = create(:country, iso_a2: 'NL', geom: multipolygon([3.5, 51, 7, 53.5], [-69, 12, -68, 13]))
      original = netherlands.geom.as_text
      shape = described_class.collection(codes: %w[BE NL LU], key: 'thematic_benelux_v1')

      expect(shape[:viewbox].split.map(&:to_f)).to eq([3.5, -53.5, 3.5, 2.5])
      expect(netherlands.reload.geom.as_text).to eq(original)
      expect(Achievements::Registry.find('thematic_benelux_v1').region_codes).to include('NL')
    end

    it 'frames Europe without Russian Pacific territory or overseas possessions' do
      create(:country, iso_a2: 'FR', geom: multipolygon([-5, 43, 8, 51], [-54, 2, -51, 6]))
      create(:country, iso_a2: 'RU', geom: multipolygon([30, 50, 179, 70], [-180, 60, -170, 70]))
      create(:country, iso_a2: 'NO', geom: multipolygon([5, 58, 31, 71], [3, -55, 4, -54]))

      shape = described_class.collection(codes: %w[FR RU NO], key: 'continent_europe')

      expect(shape[:viewbox].split.map(&:to_f)).to eq([-5, -71, 65, 28])
      expect(shape[:path].scan(/M/).size).to eq(3)
      expect(shape[:path]).not_to include(';')
    end

    it 'uses original boundaries for world collections, not the individual mainland crops' do
      create(:country, iso_a2: 'FR', geom: multipolygon([-5, 43, 8, 51], [-54, 2, -51, 6]))
      described_class.new(level: :country, codes: ['FR']).call
      described_class.collection(codes: ['FR'], key: 'continent_europe')

      shape = described_class.collection(codes: ['FR'], key: 'world_wanderer')

      expect(shape[:viewbox].split.map(&:to_f)).to eq([-54, -51, 62, 49])
      expect(shape[:path].scan(/M/).size).to eq(2)
    end

    it 'unwraps Pacific countries in the same longitude domain' do
      create(:country, iso_a2: 'NZ', geom: multipolygon([166, -46, 178, -35]))
      create(:country, iso_a2: 'FJ', geom: multipolygon([177, -19, 180, -16], [-180, -19, -178, -16]))

      shape = described_class.collection(codes: %w[NZ FJ], key: 'continent_oceania')

      expect(shape[:viewbox].split.map(&:to_f)).to eq([166, 16, 16, 30])
      expect(shape[:path].scan(/M/).size).to eq(3)
    end

    it 'does not shift a world map across Greenwich just to save a few degrees' do
      create(:country, iso_a2: 'US', geom: multipolygon([-180, -50, -30, 50]))
      create(:country, iso_a2: 'GB', geom: multipolygon([-5, -2, 5, 2]))
      create(:country, iso_a2: 'RU', geom: multipolygon([30, -50, 180, 50]))

      shape = described_class.collection(codes: %w[US GB RU], key: 'world_wanderer')

      expect(shape[:viewbox].split.map(&:to_f)).to eq([-180, -50, 360, 100])
    end

    it 'caches collections separately by member codes and framing key' do
      create(:country, iso_a2: 'DE', geom: bavaria)
      shape = described_class.collection(codes: ['DE'], key: 'continent_europe')
      Country.delete_all

      expect(described_class.collection(codes: ['DE'], key: 'continent_europe')).to eq(shape)
      expect(described_class.collection(codes: ['FR'], key: 'continent_europe')).to be_nil
      expect(described_class.collection(codes: ['DE'])).to be_nil
    end

    it 'combines country paths in one geographic frame without raster maps' do
      create(:country, iso_a2: 'DE', geom: bavaria)
      create(:country, iso_a2: 'FR', geom: 'MULTIPOLYGON (((2 45, 2 47, 4 47, 4 45, 2 45)))')

      shape = described_class.collection(codes: %w[DE FR])

      expect(shape[:viewbox].split.map(&:to_f)).to eq([2.0, -49.0, 10.0, 4.0])
      expect(shape[:path].scan(/M/).size).to eq(2)
      expect(shape[:path]).not_to include(';')
    end

    it 'returns no fabricated shape when boundaries are unavailable' do
      expect(described_class.collection(codes: ['XX'])).to be_nil
    end
  end
end
