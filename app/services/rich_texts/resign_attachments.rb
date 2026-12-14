# frozen_string_literal: true

module RichTexts
  # A rich text body stores a signed global id for each attachment. Once
  # SECRET_KEY_BASE changes those ids no longer verify and the attachment
  # disappears from the page, so ids signed with the old secret are signed
  # again with the current one. Ids that verify with neither are left alone.
  class ResignAttachments
    SGID = /sgid="([^"]+)"/

    def initialize(old_secret)
      key = Rails.application.key_generator(old_secret).generate_key('signed_global_ids')
      @old_verifier = GlobalID::Verifier.new(key)
    end

    def call
      ActionText::RichText.where('body LIKE ?', '%sgid=%').find_each do |rich_text|
        body = rich_text.body_before_type_cast
        resigned = body.gsub(SGID) { %(sgid="#{resign(Regexp.last_match(1))}") }
        next if resigned == body

        ActionText::RichText.where(id: rich_text.id).update_all(['body = ?', resigned])
      end
    end

    private

    def resign(sgid)
      return sgid if SignedGlobalID.parse(sgid, for: ActionText::Attachable::LOCATOR_NAME)

      old = SignedGlobalID.parse(sgid, for: ActionText::Attachable::LOCATOR_NAME, verifier: @old_verifier)
      # Trip descriptions only attach blobs. A deleted blob is left as it is,
      # like ActionText leaves it: a raise here would stop the migration and
      # with it every boot.
      record = old && GlobalID::Locator.locate(old, only: ActiveStorage::Blob)
      record ? record.attachable_sgid : sgid
    rescue ActiveRecord::RecordNotFound
      sgid
    end
  end
end
