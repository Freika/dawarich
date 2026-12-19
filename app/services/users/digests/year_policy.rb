# frozen_string_literal: true

module Users
  module Digests
    class YearPolicy
      MIN_YEAR = 1970
      DECEMBER = 12

      def self.generatable?(year, user:, now: Time.current)
        new(user, now).generatable?(year)
      end

      def self.generatable_years(user, now: Time.current)
        new(user, now).generatable_years
      end

      def initialize(user, now)
        @user = user
        @now = now.in_time_zone(user.timezone_iana)
      end

      def generatable?(year)
        year >= MIN_YEAR && year_closed_or_december?(year) && user.scoped_stats.exists?(year: year)
      end

      def generatable_years
        tracked_years = user.scoped_stats.distinct.pluck(:year)
        # A failed or stalled digest can be generated again.
        existing_years = user.digests.yearly.select(:id, :year, :generation_status, :updated_at)
                             .select { |digest| digest.generation_ready? || digest.generation_pending? }
                             .map(&:year)

        (tracked_years - existing_years + [now.year]).uniq.select { |year| generatable?(year) }.sort.reverse
      end

      private

      attr_reader :user, :now

      def year_closed_or_december?(year)
        year < now.year || (year == now.year && now.month == DECEMBER)
      end
    end
  end
end
