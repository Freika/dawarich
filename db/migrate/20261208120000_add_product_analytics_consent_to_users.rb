# frozen_string_literal: true

# The Cloud product analytics choice. nil means the user has not chosen yet.
# Same columns as the PostHog attribution branch, guarded so either migration
# can run first.
class AddProductAnalyticsConsentToUsers < ActiveRecord::Migration[8.1]
  COLUMNS = {
    product_analytics_consent: :boolean,
    product_analytics_consented_at: :datetime,
    product_analytics_revoked_at: :datetime
  }.freeze

  def up
    COLUMNS.each do |name, type|
      add_column :users, name, type unless column_exists?(:users, name)
    end
  end

  def down
    COLUMNS.each_key do |name|
      remove_column :users, name if column_exists?(:users, name)
    end
  end
end
