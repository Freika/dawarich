# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RichTexts::ResignAttachments do
  let(:old_secret) { '"CHANGE_ME"' }
  let(:trip) { create(:trip) }
  let(:blob) do
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new('png'), filename: 'photo.png', content_type: 'image/png')
  end

  def sgid_signed_with(secret)
    verifier = GlobalID::Verifier.new(Rails.application.key_generator(secret).generate_key('signed_global_ids'))
    blob.to_sgid(expires_in: nil, for: 'attachable', verifier:).to_s
  end

  def store_description(sgid)
    html = %(<div>Notes<action-text-attachment sgid="#{sgid}"></action-text-attachment></div>)
    ActionText::RichText.where(record: trip, name: 'description').update_all(['body = ?', html])
  end

  def attached_blobs
    trip.reload.description.body.attachables.grep(ActiveStorage::Blob)
  end

  it 'makes attachments signed with the old secret show again' do
    store_description(sgid_signed_with(old_secret))
    expect(attached_blobs).to be_empty

    described_class.new(old_secret).call

    expect(attached_blobs).to eq([blob])
  end

  it 'leaves attachments signed with the current secret untouched' do
    current = sgid_signed_with(Rails.application.secret_key_base)
    store_description(current)

    described_class.new(old_secret).call

    expect(trip.reload.description.body.to_html).to include(current)
    expect(attached_blobs).to eq([blob])
  end

  it 'does not re-sign an attachment signed with a third secret' do
    forged = sgid_signed_with('some other secret')
    store_description(forged)

    described_class.new(old_secret).call

    expect(attached_blobs).to be_empty
  end
end
