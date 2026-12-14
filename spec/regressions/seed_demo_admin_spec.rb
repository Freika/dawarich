# frozen_string_literal: true

require 'rails_helper'

# Outside development the first admin registers through /setup, so seeds must
# not create the publicly documented demo account there.
RSpec.describe 'db/seeds.rb first user' do
  before do
    create(:country)
    create(:region)
    create(:disputed_area)
    Timezone.create!(tzid: 'Etc/UTC', geom: 'SRID=4326;POLYGON((0 0, 1 0, 1 1, 0 1, 0 0))')
  end

  it 'creates no user in production' do
    allow(Rails.env).to receive(:production?).and_return(true)

    load Rails.root.join('db/seeds.rb')

    expect(User.count).to eq(0)
  end

  it 'creates demo@dawarich.app with the documented password in development' do
    allow(Rails.env).to receive(:development?).and_return(true)

    load Rails.root.join('db/seeds.rb')

    user = User.sole
    expect(user).to have_attributes(email: 'demo@dawarich.app', admin: true)
    expect(user.valid_password?('safepassword')).to be(true)
  end
end
