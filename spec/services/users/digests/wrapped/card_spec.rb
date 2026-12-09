# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::Digests::Wrapped::Card do
  let(:digest) { create(:users_digest, year: 2026, travel_patterns: { 'visited_country_codes' => %w[DE FR] }) }
  let(:defaults) { Users::Digest::WRAPPED_VISIBILITY_DEFAULTS }

  before do
    allow(Users::Digests::Wrapped::WorldMap).to receive(:paths)
      .and_return('DE' => 'M0 0L1 1Z', 'FR' => 'M2 2L3 3Z', 'US' => 'M4 4L5 5Z')
  end

  def card(**options)
    described_class.new(digest, format: :story, distance_unit: 'km', **options)
  end

  it 'fills visited countries and carries the watermark' do
    svg = card.svg
    doc = Nokogiri::XML(svg)
    expect(doc.errors).to be_empty
    expect(doc.css('path[data-code="DE"]').attr('fill').value).to eq(described_class::VISITED_FILL)
    expect(doc.css('path[data-code="US"]').attr('fill').value).to eq(described_class::LAND_FILL)
    expect(svg).to include('dawarich.app')
  end

  it 'still renders without a map when the map query fails' do
    summary_card = card
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(Users::Digests::Wrapped::WorldMap).to receive(:paths).and_call_original
    allow(ExceptionReporter).to receive(:call)
    allow(ApplicationRecord.connection).to receive(:select_rows)
      .and_raise(ActiveRecord::StatementInvalid, 'TopologyException')

    svg = summary_card.svg
    doc = Nokogiri::XML(svg)

    expect(doc.errors).to be_empty
    expect(doc.css('path[data-code]')).to be_empty
    expect(svg).to include('dawarich.app')
  end

  it 'never renders city names' do
    svg = card(visibility: defaults.merge('city_names' => true)).svg
    expect(svg).not_to include('Berlin')
  end

  it 'shows the distance by default' do
    expect(card.svg).to include('500 km')
  end

  it 'hides the distance when the toggle is off' do
    svg = card(visibility: defaults.merge('distance' => false)).svg
    expect(svg).not_to include('500 km')
  end

  it 'stamps country names only while the map is public', :aggregate_failures do
    %i[story og].each do |format|
      shown = described_class.new(digest, format:, distance_unit: 'km', visibility: defaults).svg
      hidden = described_class.new(digest, format:, distance_unit: 'km', visibility: defaults.merge('map' => false)).svg

      expect(shown.upcase).to include('GERMANY')
      expect(hidden.upcase).not_to include('GERMANY')
    end
  end

  it 'breaks a long country name on the preview card instead of shrinking it out of sight' do
    digest.update!(toponyms: [{ 'country' => 'Saint Vincent and the Grenadines', 'cities' => [] }])

    doc = Nokogiri::XML(described_class.new(digest, format: :og, distance_unit: 'km', visibility: defaults).svg)
    lines = doc.css('text').select { |node| node.text.match?(/SAINT VINCENT|GRENADINES/) }

    expect(lines.map(&:text).join(' ')).to eq('SAINT VINCENT AND THE GRENADINES')
    expect(lines.size).to eq(2)
    expect(lines.map { |node| node['font-size'].to_i }).to all(be >= 18)
  end

  it 'leaves the map out when the map toggle is off' do
    doc = Nokogiri::XML(card(visibility: defaults.merge('map' => false)).svg)
    expect(doc.css('path[data-code]')).to be_empty
    expect(doc.to_s).to include('dawarich.app')
  end

  it 'compresses long German labels and big numbers to fit' do
    I18n.with_locale(:de) do
      digest.update!(distance: 9_876_543_000)
      svg = card.svg
      expect(Nokogiri::XML(svg).errors).to be_empty
      expect(svg).to include('lengthAdjust="spacingAndGlyphs"')
    end
  end

  it 'shrinks the font of text that would overflow, because librsvg ignores textLength' do
    I18n.with_locale(:de) do
      digest.update!(distance: 9_876_543_000)
      node = Nokogiri::XML(card(scene: :distance).svg).css('text').find { _1.text == '9.876.543 km' }
      expect(node['font-size'].to_i).to be < 180
    end
  end

  it 'escapes text and drops emoji' do
    I18n.with_locale(:es) do
      allow(digest).to receive(:distance_comparison_text).and_return('A&B <x> 🌕')
      svg = card(scene: :distance).svg
      expect(svg).to include('A&amp;B &lt;x&gt;')
      expect(svg).not_to include('🌕')
    end
  end

  it 'renders the title, value and detail of a non-summary scene' do
    svg = card(scene: :countries).svg
    expect(Nokogiri::XML(svg).errors).to be_empty
    expect(svg).to include(I18n.t('wrapped.scenes.countries.title'))
    expect(svg).to include('>3<')
    expect(svg).to include(I18n.t('wrapped.scenes.countries.new', count: 1))
  end

  it 'raises SceneUnavailable for a scene hidden by a toggle' do
    expect { card(scene: :distance, visibility: defaults.merge('distance' => false)).svg }
      .to raise_error(described_class::SceneUnavailable)
  end

  it 'raises SceneUnavailable for a scene without data' do
    expect { card(scene: :transport).call }.to raise_error(described_class::SceneUnavailable)
  end

  it 'uses the stored visibility by default' do
    digest.update_wrapped_visibility!('distance' => '0')
    expect(card.svg).not_to include('500 km')
  end

  it 'rejects an unknown format' do
    expect { described_class.new(digest, format: :square, distance_unit: 'km') }.to raise_error(KeyError)
  end

  { story: [1080, 1920], og: [1200, 630] }.each do |format, size|
    it "renders a #{format} PNG at #{size.join('x')}" do
      png = described_class.new(digest, format: format, distance_unit: 'km').call

      expect(png.b).to start_with("\x89PNG\r\n\x1A\n".b)
      expect(png.byteslice(16, 8).unpack('NN')).to eq(size)
    end
  end
end
