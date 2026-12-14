# frozen_string_literal: true

# Runs on the first boot that replaces the SECRET_KEY_BASE placeholder with a
# generated key (Dawarich::SecretKeyBase). Images in trip descriptions were
# signed with the placeholder and disappear until they are signed again.
class ResignRichTextAttachments < ActiveRecord::Migration[8.1]
  def up
    old_secret = Dawarich::SecretKeyBase.replaced
    RichTexts::ResignAttachments.new(old_secret).call if old_secret
  end

  # Nothing to undo: rolling the image back also restores the placeholder secret,
  # and these ids are only valid for the generated key.
  def down; end
end
