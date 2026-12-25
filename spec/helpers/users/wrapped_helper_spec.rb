# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::WrappedHelper, type: :helper do
  describe '#wrapped_sticker_url' do
    let(:digest) { instance_double(Users::Digest, public_accessible?: public_accessible, sharing_uuid: 'uuid-123') }
    let(:public_accessible) { true }

    it 'uses the instance shared digest link on self-hosted' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

      url = helper.wrapped_sticker_url(digest)
      expect(url).to eq(shared_users_digest_url('uuid-123'))
      expect(url).not_to include('dawarich.app')
      expect(url).not_to include('2026')
    end

    it 'uses the shared digest link on cloud' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)

      expect(helper.wrapped_sticker_url(digest)).to eq(shared_users_digest_url('uuid-123'))
    end

    context 'when the digest is not public' do
      let(:public_accessible) { false }

      it 'returns no link' do
        allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

        expect(helper.wrapped_sticker_url(digest)).to be_nil
      end
    end
  end
end
