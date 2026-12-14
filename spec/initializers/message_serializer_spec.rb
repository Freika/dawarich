# frozen_string_literal: true

require 'rails_helper'

# Signed messages (Active Storage URLs and signed ids among them) must never be
# Marshal-loaded: with Marshal, anyone who knows SECRET_KEY_BASE can sign a
# payload that runs code during verification, before any purpose check.
RSpec.describe 'Signed message serialization' do
  def forger(serializer)
    ActiveSupport::MessageVerifier.new(
      Rails.application.key_generator.generate_key('ActiveStorage'),
      serializer: serializer
    )
  end

  it 'accepts a JSON message signed with the application key' do
    expect(ActiveStorage.verifier.verified(forger(JSON).generate('blob-key'))).to eq('blob-key')
  end

  it 'does not deserialize a Marshal message signed with the application key' do
    message = forger(Marshal).generate(1..2)

    expect { ActiveStorage.verifier.verified(message) }
      .to raise_error(RuntimeError, 'Unsupported serialization format')
  end
end
