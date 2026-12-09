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
        VISITED_FILL = '#b3262b'
        LAND_FILL = '#c9d6cb'
        COVER = '#5b1a2a'
        FOIL = '#d6b160'
        INK = '#1d2733'
        INK_SOFT = '#4a5562'
        STAMP_INKS = %w[#b3262b #2846a6 #1e7a4b #6a3c9c].freeze
        STAMP_LIMIT = 3
        # Oswald and JetBrains Mono come from vendor/fonts/wrapped through config/fontconfig/fonts.conf.
        FONT = 'Oswald, Noto Sans CJK SC, DejaVu Sans, sans-serif'
        MONO = 'JetBrains Mono, DejaVu Sans Mono, monospace'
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

        def stats
          scenes.select { |item| STAT_KEYS.include?(item[:key]) }
        end

        def map?
          summary? && visibility['map']
        end

        def map_paths
          visited = digest.visited_country_codes.to_set
          WorldMap.paths.map do |code, path|
            land = %(<path data-code="#{escape(code)}" d="#{escape(path)}" fill="#{LAND_FILL}"/>)
            next land unless visited.include?(code)

            main, rest = WorldMap.split_main(path)
            visited_path = %(<path data-code="#{escape(code)}" d="#{escape(main)}" fill="#{VISITED_FILL}"/>)
            rest.present? ? %(#{visited_path}<path d="#{escape(rest)}" fill="#{LAND_FILL}"/>) : visited_path
          end.join("\n")
        end

        # Country names only appear where the public map already shows them.
        def stamp_countries
          return [] unless visibility['map']

          Array(digest.toponyms).filter_map { |entry| entry['country'].presence }.first(STAMP_LIMIT)
        end

        def stamp_ink(index)
          STAMP_INKS[index % STAMP_INKS.size]
        end

        # A stamp outline in one of three shapes, so a row of stamps never repeats itself.
        def stamp_frame(index, center_x:, center_y:, width:, height:, stroke:)
          ink = stamp_ink(index)
          left = center_x - (width / 2.0)
          top = center_y - (height / 2.0)
          outline = %(fill="none" stroke="#{ink}" stroke-width="#{stroke}")
          case index % 3
          when 1
            radii = %(rx="#{(width * 0.54).round}" ry="#{(height * 0.61).round}")
            %(<ellipse cx="#{center_x}" cy="#{center_y}" #{radii} #{outline}/>)
          when 2
            inset = stroke * 2
            inner = %(fill="none" stroke="#{ink}" stroke-width="#{(stroke * 0.45).round(1)}")
            %(<rect x="#{left}" y="#{top}" width="#{width}" height="#{height}" rx="6" #{outline}/>) +
              %(<rect x="#{left + inset}" y="#{top + inset}" width="#{width - (inset * 2)}" ) +
              %(height="#{height - (inset * 2)}" rx="4" #{inner}/>)
          else
            corner = (height * 0.13).round
            %(<rect x="#{left}" y="#{top}" width="#{width}" height="#{height}" rx="#{corner}" #{outline}/>)
          end
        end

        # Fine wavy security-paper lines across a page.
        def guilloche(left:, top:, width:, height:, color:, lines: 18)
          step = height.to_f / lines
          (0...lines).map do |line|
            points = (0..width).step(24).map do |x|
              wave = (9 * Math.sin((x / 46.0) + line)) + (4 * Math.sin((x / 13.0) + (line * 2)))
              y = top + (step * (line + 0.5)) + wave
              "#{left + x},#{y.round(1)}"
            end
            attributes = %(fill="none" stroke="#{color}" stroke-width="1" stroke-opacity="0.45")
            %(<polyline points="#{points.join(' ')}" #{attributes}/>)
          end.join("\n")
        end

        def mrz
          parts = ["P<DAW#{digest.year}"]
          parts << "#{digest.distance.to_i / 1000}KM" if visibility['distance']
          parts.join('<<').ljust(44, '<')
        end

        # Shrinks text to fit max_width, never below min_font_size; past that the glyphs are condensed instead.
        def text(value, left:, top:, font_size:, max_width:, bold: false, fill: INK, opacity: 1, spacing: 0,
                 anchor: 'start', font: FONT, min_font_size: 0)
          content = clean(value)
          measure = ->(size) { estimated_width(content, font_size: size, bold:, spacing:, mono: font == MONO) }
          natural = measure.call(font_size)
          font_size = [(font_size * max_width * FIT_MARGIN / natural).floor, min_font_size].max if natural > max_width
          attributes = {
            x: left, y: top, fill:, 'fill-opacity': opacity, 'font-family': font, 'font-size': font_size,
            'text-anchor': anchor,
            'font-weight': (bold ? 700 : 400), 'letter-spacing': spacing
          }
          if content.length > LENGTH_THRESHOLD || natural > max_width
            attributes.merge!(textLength: [measure.call(font_size), max_width].min, lengthAdjust: 'spacingAndGlyphs')
          end
          rendered = attributes.map { |name, attribute| %(#{name}="#{escape(attribute)}") }.join(' ')
          "<text #{rendered}>#{escape(content)}</text>"
        end

        # A stamp label that would shrink below min_font_size breaks into two lines at the middle space.
        def stamp_label(value, left:, top:, font_size:, max_width:, min_font_size:, fill:)
          content = clean(value)
          options = { left:, font_size:, max_width:, bold: true, fill:, anchor: 'middle' }
          width = estimated_width(content, font_size:, bold: true, spacing: 0, mono: false)
          fitted = (font_size * max_width * FIT_MARGIN / width).floor
          return text(content, top:, **options) if fitted >= min_font_size || !content.include?(' ')

          middle = content.length / 2
          split = content.each_char.with_index.filter_map { |char, index| index if char == ' ' }
                         .min_by { |index| (index - middle).abs }
          gap = (min_font_size * 0.6).round
          options[:min_font_size] = min_font_size
          text(content[0...split], top: top - gap, **options) + text(content[(split + 1)..], top: top + gap, **options)
        end

        def estimated_width(content, font_size:, bold:, spacing:, mono:)
          ems = content.each_char.sum { |char| mono ? 0.6 : char_width(char, bold) }
          (ems * font_size + spacing * content.length).round
        end

        def char_width(char, bold)
          return 1.0 if char.match?(WIDE_CHAR)
          return 0.25 if char == ' '

          # Oswald is condensed: its capitals and figures run about half an em.
          base = char.match?(/[[:upper:][:digit:]]/) ? 0.48 : 0.42
          bold ? base + 0.04 : base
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
