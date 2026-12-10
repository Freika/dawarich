# frozen_string_literal: true

# Opt-in choices a user makes about optional services. nil means the user has
# not been asked yet, so the app can prompt once and then respect the answer.
module ConsentChoices
  extend ActiveSupport::Concern

  included do
    # prefix avoids `granted?`/`declined?` collisions.
    attribute :changelog_consent, :integer
    enum :changelog_consent, { declined: 0, granted: 1 }, prefix: :changelog_consent
  end

  def changelog_prompt_pending?
    changelog_consent.nil?
  end

  # Cloud product analytics (Rybbit) runs only for a user who allowed it.
  def analytics_tracked?
    !DawarichSettings.self_hosted? && product_analytics_consent == true
  end

  def analytics_choice_pending?
    !DawarichSettings.self_hosted? && product_analytics_consent.nil?
  end
end
