# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Analytics::Upload do
  describe '.token' do
    it 'is a short opaque value that is the same for the same upload' do
      expect(described_class.token(42)).to match(/\A\h{16}\z/)
      expect(described_class.token(42)).to eq(described_class.token(42))
    end

    it 'differs between uploads and does not reveal the database id' do
      expect(described_class.token(42)).not_to eq(described_class.token(43))
      expect(described_class.token(1_234_567)).not_to include('1234567')
    end
  end

  describe '.id_for' do
    it 'is the import itself for a single-file upload and the shared id otherwise' do
      expect(described_class.id_for(build(:import, id: 5))).to eq(5)
      expect(described_class.id_for(build(:import, id: 6, archive_import_id: 5))).to eq(5)
    end
  end

  describe '.imports' do
    let(:user) { create(:user) }

    it 'finds every import of the upload, including the one whose id it carries' do
      first = create(:import, user:)
      first.update!(archive_import_id: first.id)
      second = create(:import, user:, archive_import_id: first.id)
      create(:import, user:)
      create(:import, archive_import_id: first.id)

      expect(described_class.imports(user.id, first.id)).to contain_exactly(first, second)
    end
  end
end
