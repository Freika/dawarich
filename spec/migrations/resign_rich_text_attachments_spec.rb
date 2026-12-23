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

  it 'repairs attachments once when storage becomes writable on a later boot' do
    described_class.new.up
    expect(attached_blobs).to be_empty

    Dawarich::SecretKeyBase.replaced = placeholder
    expect(RichTexts::ResignAttachments).to receive(:new).once.and_call_original
    2.times { RichTexts::ResignAttachments.after_key_replacement }

    expect(attached_blobs).to eq([blob])
    expect(trip.description.to_plain_text).to start_with('Notes')
  end

  it 'repairs a partially re-signed description and leaves it unchanged on replay' do
    Dawarich::SecretKeyBase.replaced = placeholder
    current = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('new'), filename: 'new.png',
                                                     content_type: 'image/png')
    attachment = %(<action-text-attachment sgid="#{current.attachable_sgid}"></action-text-attachment>)
    description = trip.reload.description
    html = description.body_before_type_cast.sub('</div>', "#{attachment}</div>")
    description.update_column(:body, html)

    described_class.new.up

    expect(attached_blobs).to eq([blob, current])
    expect(description.reload.body_before_type_cast).to include(attachment)
    expect { described_class.new.up }.not_to(change { description.reload.body_before_type_cast })
  end

  it 're-signs trip description attachments after the placeholder was replaced, keeping the text' do
    Dawarich::SecretKeyBase.replaced = placeholder

    described_class.new.up

    expect(attached_blobs).to eq([blob])
    expect(trip.description.to_plain_text).to start_with('Notes')
  end
end
