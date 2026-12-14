# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DeviseMailer, type: :mailer do
  it 'uses the recipient saved locale for authentication email' do
    user = create(:user, settings: { 'locale' => 'fr' })

    mail = described_class.reset_password_instructions(user, 'reset-token')

    expect(Devise.mailer).to eq(DeviseMailer)
    expect(mail.subject).to eq('Instructions de réinitialisation du mot de passe')
    expect(mail.html_part.decoded).to include('Réinitialiser mon mot de passe')
    expect(mail.text_part.decoded).to include('Ce lien expire dans 6 heures.')
  end

  describe '#reset_password_instructions' do
    let(:user) { create(:user, email: 'reset-me@example.com') }
    let(:mail) { described_class.reset_password_instructions(user, 'reset-token') }

    it 'sends both an html and a plain-text part' do
      expect(mail.content_type).to start_with('multipart/alternative')
      expect(mail.html_part).to be_present
      expect(mail.text_part).to be_present
    end

    it 'wraps the html part in a full document' do
      html = mail.html_part.decoded

      expect(html).to include('<!DOCTYPE html>')
      expect(html).to include('<body>')
    end

    it 'puts the reset link in both parts' do
      expect(mail.html_part.decoded).to include('reset_password_token=reset-token')
      expect(mail.text_part.decoded).to include('reset_password_token=reset-token')
    end

    it 'names Dawarich and the link lifetime without echoing the address' do
      [mail.html_part.decoded, mail.text_part.decoded].each do |body|
        expect(body).to include('Dawarich account')
        expect(body).to include('6 hours')
        expect(body).not_to include('reset-me@example.com')
      end
    end
  end

  {
    email_changed: ->(user) { [user] },
    password_change: ->(user) { [user] },
    unlock_instructions: ->(user) { [user, 'token'] }
  }.each do |action, args|
    it "sends #{action} with an html and a plain-text part" do
      user = create(:user)

      mail = described_class.public_send(action, *args.call(user))

      expect(mail.html_part.decoded).to include('<!DOCTYPE html>')
      expect(mail.text_part.decoded).to be_present
    end
  end
end
