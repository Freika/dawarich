# frozen_string_literal: true

# Points-domain tile epoch. ⛔ KEY_PREFIX is deployed state: live Redis holds
# keys in this exact format — never change it in a refactor (pinned by spec).
class Points::TileEpoch < TileEpoch
  KEY_PREFIX = 'points:tile_epoch'

  class << self
    # Every writer that adds or removes points bumps the epoch, so the cached
    # list of tracked years is dropped here too. It waits for the commit, or a
    # concurrent read could cache the old list again for a day.
    def bump(user_id, timestamps: nil)
      super
      ActiveRecord.after_all_transactions_commit { expire_years_tracked(user_id) }
    end

    private

    def expire_years_tracked(user_id)
      Rails.cache.delete(Cache::UserKeys.years_tracked(user_id))
    rescue StandardError => e
      log_bump_failure(user_id, e)
    end
  end
end
