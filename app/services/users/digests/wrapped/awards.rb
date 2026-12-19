# frozen_string_literal: true

module Users
  module Digests
    module Wrapped
      # Read earned dates from the collection. Unlock notifications can arrive years
      # later on an import, or be absent altogether after a silent rebuild.
      class Awards
        RARITIES = %w[Legendary Epic Rare Common].freeze
        HIGHLIGHTS = 5

        def initialize(user, year, visibility: nil)
          @visibility = visibility
          @user = user
          @zone = ActiveSupport::TimeZone[user.timezone_iana]
          start = @zone.local(year, 1, 1)
          @window = [start, user.data_window_start].compact.max..start.end_of_year
        end

        def call
          return unless @user.feature_enabled?(:achievements)

          @state = Achievements::Progress.exploration_for(@user).state || {}
          cards = regions + sets + collectibles
          return if cards.empty?

          picks = cards.min_by(HIGHLIGHTS) do |card|
            [RARITIES.index(card[:rarity]) || RARITIES.size, card[:date], card[:name]]
          end
          picks.each do |card|
            card.delete(:date) if @visibility && @visibility['dates'] != true
            prepare_artwork(card)
          end
          attach_shapes(picks)
          { featured: picks.first, others: picks.drop(1), total: cards.size }
        end

        private

        def regions
          @state.fetch('earned', {}).filter_map do |code, earned|
            date = earned_date(earned)
            next unless date

            country = Achievements::Registry.find("country_#{code.downcase}")
            if country
              { name: country.card['place'], rarity: country.card['rarity'], date:, code:, level: :country }
            elsif (parent = Achievements::Registry.subdivision_parent_for(code))
              { name: parent.regions.fetch(code), rarity: parent.card.dig('rarities', code) || 'Common',
                date:, code:, level: :subdivision }
            end
          end
        end

        def sets
          awards = @user.user_achievements.pluck(:achievement_key, :earned_at).to_h
          awards.keys.filter_map do |key|
            definition = Achievements::Registry.find(key)
            next if !definition || definition.kind == 'region_set'
            next if definition.flat? && @state.dig('earned', definition.country)

            presenter = Achievements::SetPresenter.new(definition:, state: @state, timezone: @zone.name, awards:)
            date = presenter.completed_on
            next unless date && (@window.begin.to_date..@window.end.to_date).cover?(date)

            { name: presenter.name, rarity: presenter.rarity, date:, definition: }
          end
        end

        def collectibles
          cards = @user.achievement_collectibles.visible.where('level > 0')
          if @visibility
            return [] unless Achievements::CollectionState.find_by(user: @user)&.shareable?

            cards = cards.includes(:city_selection, selection: :place)
          end
          cards.filter_map do |card|
            card = public_card(card) if @visibility
            next unless card

            # A later level must not move this year's award into a different passport.
            levels = card.data.fetch('levels', { card.level.to_s => card.earned_at })
            level, date = levels.filter_map do |number, time|
              day = earned_date(time)
              [number.to_i, day] if day && number.to_i.between?(1, card.level)
            end.max
            next unless date

            card.level = level
            presenter = Achievements::CollectiblePresenter.new(card)
            { name: collectible_name(presenter), rarity: presenter.rarity, date:, collectible: card }
          end
        end

        # Use the same privacy-filtered levels as the standalone shared card.
        def public_card(card)
          return unless card.publishable?

          if card.series == 'city'
            # Avoid rebuilding a mosaic on every view when there is nothing to mask.
            @masker ||= Maps::PrivacyZoneMasker.new(@user)
            return card unless @masker.any?
            return unless card.city_selection&.share_mosaic?
          end

          Achievements::CollectiblePresenter.new(card, public: true).card
        rescue ActiveRecord::RecordNotFound
          # A city snapshot can disappear during a collection rebuild.
          nil
        end

        def collectible_name(presenter)
          return presenter.name unless @visibility

          case presenter.card.series
          when 'return', 'seasons' then presenter.series_name # A saved place may have a private label.
          when 'city' then @visibility['city_names'] == true ? presenter.name : presenter.series_name
          when 'park', 'milestone' then @visibility['map'] == true ? presenter.name : presenter.series_name
          else presenter.name
          end
        end

        # Only the five selected cards need artwork. Never send source records or
        # private place identifiers to the view, including in material seeds.
        def prepare_artwork(card)
          collectible = card.delete(:collectible)
          return collectible_artwork(card, collectible) if collectible

          definition = card.delete(:definition)
          if @visibility && @visibility['map'] != true
            label = card[:level] == :subdivision ? 'regions' : 'countries'
            label = 'themes' if definition&.thematic?
            card.delete(:code)
            card[:name] = I18n.t("achievements.ui.#{label}")
            card[:shape] = Achievements::GlobeArtwork.neutral
            return
          end

          if definition && definition.kind != 'country'
            card[:geography_key] = definition.key
            card[:shape] = Achievements::RegionSilhouettes.collection(
              codes: definition.region_codes, key: definition.key
            )
          else
            card.merge!(level: :country, code: definition.country) if definition
            card[:geography_key] = card[:level] == :country ? "country_#{card[:code].downcase}" : card[:code]
          end
        end

        def collectible_artwork(card, collectible)
          series = collectible.series
          if hide_collectible_artwork?(series)
            card[:shape] = Achievements::GlobeArtwork.neutral
            return
          end

          card[:geography_key] = if @visibility && %w[return seasons].include?(series)
                                   "collectible-#{series}"
                                 else
                                   "collectible-#{series}-#{collectible.subject_key}"
                                 end
          card[:shape] = Achievements::SeriesArtwork.call(
            collectible, public: !@visibility.nil?, opened_during: @window
          )
        end

        def hide_collectible_artwork?(series)
          return false unless @visibility
          return true if series == 'city' && @visibility['city_names'] != true

          %w[city park milestone].include?(series) && @visibility['map'] != true
        end

        def earned_date(value)
          time = value.is_a?(String) ? Time.iso8601(value) : value
          time.in_time_zone(@zone).to_date if time && @window.cover?(time)
        rescue ArgumentError
          nil
        end

        def attach_shapes(picks)
          picks.select { |card| card[:code] }.group_by { |card| card[:level] }.each do |level, cards|
            shapes = Achievements::RegionSilhouettes.new(level:, codes: cards.pluck(:code).uniq).call
            cards.each { |card| card[:shape] = shapes[card[:code]] }
          end
        end
      end
    end
  end
end
