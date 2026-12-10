# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261208120000_add_product_analytics_consent_to_users.rb')

RSpec.describe AddProductAnalyticsConsentToUsers, :non_transactional do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }

  after do
    migration.migrate(:up)
    User.reset_column_information
  end

  it 'rolls back and replays, leaving every existing user not yet asked' do
    user = create(:user)

    migration.migrate(:down)
    expect(connection.column_exists?(:users, :product_analytics_consent)).to be(false)

    2.times { migration.migrate(:up) }
    User.reset_column_information

    expect(User.find(user.id)).to have_attributes(product_analytics_consent: nil, product_analytics_consented_at: nil,
                                                  product_analytics_revoked_at: nil)
  end
end
