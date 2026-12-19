# frozen_string_literal: true

# Complete pre-existing annual digests without regenerating the year or sending another email.
class Users::Digests::Yearly::EntryDatesJob < ApplicationJob
  queue_as :digests

  def perform(user_id, digest_id)
    user = find_user_or_skip(user_id) || return
    digest = user.digests.yearly.find_by(id: digest_id)
    return if !digest || digest.travel_patterns.to_h.key?('first_entry_dates')

    dates = Users::Digests::CountryEntries.new(user, digest.year).dates
    digest.with_lock do
      # A normal recalculation may have finished during the aggregation.
      patterns = digest.travel_patterns.to_h
      next if patterns.key?('first_entry_dates')

      digest.update!(travel_patterns: patterns.merge('first_entry_dates' => dates))
    end
  end
end
