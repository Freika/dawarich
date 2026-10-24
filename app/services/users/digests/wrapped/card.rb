# frozen_string_literal: true

require 'erb'

module Users
  module Digests
    module Wrapped
      class Card
        class SceneUnavailable < StandardError; end

        FORMATS = {
          story: { width: 1080, height: 1920 },
          og: { width: 1200, height: 630 }
        }.freeze
        STAT_KEYS = %i[distance countries cities].freeze
        VISITED_FILL = '#ffd166'
        FONT = 'DejaVu Sans, Noto Sans CJK SC, sans-serif'
        LENGTH_THRESHOLD = 18
        FIT_MARGIN = 0.95
        WIDE_CHAR = Regexp.union(
          /\p{Han}|\p{Hiragana}|\p{Katakana}|\p{Hangul}/,
          /\p{In_CJK_Symbols_and_Punctuation}|\p{In_Halfwidth_and_Fullwidth_Forms}/
        )
        DROPPED_CHARS = /[\p{Extended_Pictographic}\u{FE0F}\u{200D}\u{20E3}]/

        def initialize(digest, format:, distance_unit:, scene: :summary, visibility: digest.wrapped_visibility)
          @digest = digest
          @format = format.to_sym
          @size = FORMATS.fetch(@format)
          @scene_key = scene.to_sym
          @visibility = visibility.to_h.stringify_keys
          @scenes = Scenes.new(digest, distance_unit:).public(@visibility)
        end

        def call
          SvgRasterizer.call(svg, width: size[:width], height: size[:height])
        end

        def svg
          scene
          ERB.new(template.read).result(binding)
        end

        private

        attr_reader :digest, :format, :size, :scene_key, :visibility, :scenes

        def template
          Rails.root.join("app/services/users/digests/wrapped/card_#{format}.svg.erb")
        end

        def scene
          @scene ||= scenes.find { |item| item[:key] == scene_key } ||
                     raise(SceneUnavailable, "Wrapped scene #{scene_key} is not available")
        end

        def summary?
          scene_key == :summary
        end

        def eyebrow
          I18n.t('wrapped.card.eyebrow', year: digest.year).upcase
        end

        def stats
          scenes.select { |item| STAT_KEYS.include?(item[:key]) }
        end

        def map?
          summary? && visibility['map']
        end

        def map_paths
          visited = digest.visited_country_codes.to_set
          WorldMap.paths.map do |code, path|
            paint = visited.include?(code) ? %(fill="#{VISITED_FILL}") : 'fill="#ffffff" fill-opacity="0.18"'
            %(<path data-code="#{escape(code)}" d="#{escape(path)}" #{paint}/>)
          end.join("\n")
        end

        def text(value, left:, top:, font_size:, max_width:, bold: false, fill: '#ffffff', opacity: 1, spacing: 0)
          content = clean(value)
          measure = ->(size) { estimated_width(content, font_size: size, bold:, spacing:) }
          natural = measure.call(font_size)
          font_size = (font_size * max_width * FIT_MARGIN / natural).floor if natural > max_width
          attributes = {
            x: left, y: top, fill:, 'fill-opacity': opacity, 'font-family': FONT, 'font-size': font_size,
            'font-weight': (bold ? 700 : 400), 'letter-spacing': spacing
          }
          if content.length > LENGTH_THRESHOLD || natural > max_width
            attributes.merge!(textLength: [measure.call(font_size), max_width].min, lengthAdjust: 'spacingAndGlyphs')
          end
          rendered = attributes.map { |name, attribute| %(#{name}="#{escape(attribute)}") }.join(' ')
          "<text #{rendered}>#{escape(content)}</text>"
        end

        def estimated_width(content, font_size:, bold:, spacing:)
          ems = content.each_char.sum { |char| char_width(char, bold) }
          (ems * font_size + spacing * content.length).round
        end

        def char_width(char, bold)
          return 1.0 if char.match?(WIDE_CHAR)
          return 0.35 if char == ' '

          base = char.match?(/[[:upper:][:digit:]]/) ? 0.7 : 0.6
          bold ? base + 0.08 : base
        end

        def clean(value)
          value.to_s.gsub(DROPPED_CHARS, '').squeeze(' ').strip
        end

        def escape(value)
          ERB::Util.html_escape(value.to_s)
        end
      end
    end
  end
end
