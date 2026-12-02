# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261202100000_resign_rich_text_attachments')

RSpec.describe ResignRichTextAttachments do
  let(:placeholder) { '"CHANGE_ME"' }
  let(:trip) { create(:trip) }
  let(:blob) do
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new('png'), filename: 'photo.png', content_type: 'image/png')
  end

  before do
    verifier = GlobalID::Verifier.new(Rails.application.key_generator(placeholder).generate_key('signed_global_ids'))
    sgid = blob.to_sgid(expires_in: nil, for: 'attachable', verifier:).to_s
    html = %(<div>Notes<action-text-attachment sgid="#{sgid}"></action-text-attachment></div>)
    ActionText::RichText.where(record: trip, name: 'description').update_all(['body = ?', html])
  end

  after { Dawarich::SecretKeyBase.replaced = nil }

  def attached_blobs
    trip.reload.description.body.attachables.grep(ActiveStorage::Blob)
  end

  it 'changes nothing when no placeholder was replaced' do
    expect { described_class.new.up }
      .not_to(change { ActionText::RichText.find_by(record: trip).body_before_type_cast })
  end

  it 're-signs trip description attachments after the placeholder was replaced, keeping the text' do
    Dawarich::SecretKeyBase.replaced = placeholder

    described_class.new.up

    expect(attached_blobs).to eq([blob])
    expect(trip.description.to_plain_text).to start_with('Notes')
  end
end
