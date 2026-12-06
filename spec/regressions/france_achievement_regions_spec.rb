# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'France achievement regions' do
  include ActiveJob::TestHelper

  before { Achievements::Registry.reset! }
  after { Achievements::Registry.reset! }

  it 'lists the regions that can be earned, leaving out disputed Mayotte' do
    france = Achievements::Registry.find('country_fr')

    expect(france).not_to be_flat
    expect(france.region_codes).to match_array(%w[
                                                 FR-20R FR-971 FR-972 FR-973 FR-974 FR-ARA FR-BFC FR-BRE FR-CVL
                                                 FR-GES FR-HDF FR-IDF FR-NAQ FR-NOR FR-OCC FR-PAC FR-PDL
                                               ])
  end

  it 'credits points in Paris and near the borders to one region each' do
    create(:country)
    Achievements::LoadRegions.new.call

    covering = lambda do |lon, lat|
      Region.where('ST_Covers(geom, ST_SetSRID(ST_MakePoint(?, ?), 4326))', lon, lat).pluck(:code)
    end

    expect(covering.call(2.35, 48.86)).to eq(['FR-IDF'])
    expect(covering.call(7.75, 48.58)).to eq(['FR-GES'])
    expect(covering.call(2.90, 42.70)).to eq(['FR-OCC'])
  end

  it 'credits earlier French visits once the regions are loaded, without keeping the single-card award' do
    require Rails.root.join('db/migrate/20261129120000_load_france_regions.rb')
    user = create(:user)
    create(:country)
    Achievements::LoadRegions.new.call
    Region.where('code LIKE ?', 'FR-%').delete_all
    8.times { |i| create(:point, user:, longitude: 2.35, latitude: 48.86, timestamp: 1_767_225_600 + (i * 600)) }
    Achievements::RegionSetChecker.new(user, notify: false).call
    create(:user_achievement, user:, achievement_key: 'country_fr')

    perform_enqueued_jobs { LoadFranceRegions.new.up }

    earned = Achievements::Progress.find_by(user:, achievement_key: 'exploration').state['earned']
    expect(earned).to have_key('FR-IDF')
    expect(user.user_achievements.where(achievement_key: 'country_fr')).not_to exist
  end

  it 'gives France back after the upgrade to a user who has visited every region' do
    require Rails.root.join('db/migrate/20261129120000_load_france_regions.rb')
    user = create(:user)
    create(:country)
    Achievements::LoadRegions.new.call
    codes = Achievements::Registry.find('country_fr').region_codes
    spots = Region.where(code: codes).pluck(Arel.sql('ST_X(ST_PointOnSurface(geom))'),
                                            Arel.sql('ST_Y(ST_PointOnSurface(geom))'))
    Region.where('code LIKE ?', 'FR-%').delete_all
    spots.each_with_index do |(lon, lat), day|
      8.times do |i|
        create(:point, user:, longitude: lon, latitude: lat, timestamp: 1_767_225_600 + (day * 86_400) + (i * 600))
      end
    end
    Achievements::RegionSetChecker.new(user, notify: false).call
    create(:user_achievement, user:, achievement_key: 'country_fr')

    perform_enqueued_jobs { LoadFranceRegions.new.up }

    expect(spots.size).to eq(17)
    expect(user.user_achievements.where(achievement_key: 'country_fr')).to exist
  end
end
