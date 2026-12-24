# frozen_string_literal: true

module Users
  module WrappedHelper
    SELF_HOSTED_STICKER_URL =
      'https://dawarich.app/wrapped?utm_source=wrapped&utm_medium=self_hosted&utm_campaign=wrapped_2026'

    def wrapped_invitation
      today = Time.current.in_time_zone(current_user.timezone_iana).to_date
      year = if today.month == 12 && today.day >= 24
               today.year
             elsif today.month == 1 && today.day <= 15
               today.year - 1
             end
      return unless year

      digest = current_user.digests.yearly.generation_ready.find_by(year:)
      digest if digest && !digest.wrapped_banner_dismissed? && digest.wrapped_eligible?
    end

    def wrapped_sticker_url(digest)
      return SELF_HOSTED_STICKER_URL if DawarichSettings.self_hosted?

      shared_users_digest_url(digest.sharing_uuid) if digest.public_accessible?
    end

    def wrapped_shareable_scene_keys(digest, distance_unit)
      Users::Digests::Wrapped::Scenes.new(digest, distance_unit:)
                                     .public(digest.wrapped_visibility)
                                     .map { |scene| scene[:key] }
    end

    PASSPORT_FOCUS_MIN_SPAN = 50
    PASSPORT_FOCUS_PADDING = 8

    def wrapped_passport_map(passport)
      paths = Users::Digests::Wrapped::WorldMap.paths
      return if paths.empty?

      visited = passport.visited_codes
      first = passport.first_time_codes
      shapes = paths.flat_map do |code, path|
        state = if first.include?(code) then 'pp-land--new'
                elsif visited.include?(code) then 'pp-land--visited'
                end
        next [tag.path(d: path, class: 'pp-land', data: { code: code })] unless state

        main, rest = Users::Digests::Wrapped::WorldMap.split_main(path)
        [tag.path(d: main, class: state, data: { code: code }),
         (tag.path(d: rest, class: 'pp-land') if rest.present?)].compact
      end
      render 'users/wrapped/passport_chart', shapes: safe_join(shapes),
                                             title: t('wrapped.passport.map_spread', year: passport.year),
                                             focus: passport_focus_view_box(paths, visited)
    end

    # A viewBox around the main body of each visited country, so a phone shows the places, not the oceans.
    def passport_focus_view_box(paths, visited)
      boxes = visited.filter_map { |code| main_outline_box(paths[code]) if paths[code] }
      return if boxes.empty?

      min_x = boxes.map(&:first).min
      max_x = boxes.map { |box| box[2] }.max
      min_y = boxes.map { |box| box[1] }.min
      max_y = boxes.map(&:last).max
      width = [max_x - min_x, PASSPORT_FOCUS_MIN_SPAN].max + (PASSPORT_FOCUS_PADDING * 2)
      height = [max_y - min_y, PASSPORT_FOCUS_MIN_SPAN * 0.8].max + (PASSPORT_FOCUS_PADDING * 2)
      # A long east-west trip would otherwise collapse the map into a narrow strip.
      height = [height, width / 2.5].max
      center_x = (min_x + max_x) / 2.0
      center_y = (min_y + max_y) / 2.0
      top = center_y - (height / 2)
      top = top.clamp(-84, 58 - height) if height <= 142
      [center_x - (width / 2), top, width, height].map { |value| value.round(1) }.join(' ')
    end

    def main_outline_box(path)
      outline = path.split(/(?=M)/).max_by(&:length)
      numbers = outline.scan(/-?\d+(?:\.\d+)?/).map(&:to_f)
      xs = numbers.each_slice(2).map(&:first)
      ys = numbers.each_slice(2).filter_map { |pair| pair[1] }
      [xs.min, ys.min, xs.max, ys.max] if xs.any? && ys.any?
    end

    def wrapped_refreshable?(digest)
      return false unless current_user.active?

      current_year = Time.current.in_time_zone(current_user.timezone_iana).year
      digest.year == current_year && Users::Digests::YearPolicy.generatable?(digest.year, user: current_user)
    end

    PUBLIC_CTA_URL =
      'https://dawarich.app/wrapped?utm_source=wrapped&utm_medium=shared_page&utm_campaign=wrapped_2026'

    # Self-hosted public pages send visitors to the instance instead of the
    # hosted service's landing page.
    def wrapped_public_cta_url
      DawarichSettings.self_hosted? ? root_url : PUBLIC_CTA_URL
    end

    def wrapped_public_cta_label
      t(DawarichSettings.self_hosted? ? 'wrapped.public.cta_button_self_hosted' : 'wrapped.public.cta_button')
    end
  end
end
