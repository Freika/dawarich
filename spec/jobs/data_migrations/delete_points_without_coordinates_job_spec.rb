# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataMigrations::DeletePointsWithoutCoordinatesJob do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }

  def point_without_coordinates(owner, timestamp)
    create(:point, user: owner, timestamp:).tap { it.update_column(:lonlat, nil) }
  end

  it "deletes a user's points without coordinates and keeps the rest" do
    blank = point_without_coordinates(user, 1_700_000_000)
    kept = create(:point, user:, timestamp: 1_700_000_100)
    other_blank = point_without_coordinates(other_user, 1_700_000_000)

    described_class.perform_now(user.id)

    expect(Point.where(id: [blank.id, kept.id, other_blank.id]).pluck(:id)).to contain_exactly(kept.id, other_blank.id)
  end

  it 'queues one cleanup per user when started without a user' do
    user
    other_user

    expect { described_class.perform_now }
      .to have_enqueued_job(described_class).with(user.id)
      .and have_enqueued_job(described_class).with(other_user.id)
  end

  it 'runs behind imports and other background work' do
    expect { described_class.perform_later(user.id) }
      .to have_enqueued_job(described_class).on_queue('low_priority')
  end
end
