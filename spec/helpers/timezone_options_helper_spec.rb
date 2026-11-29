# frozen_string_literal: true

require 'rails_helper'

RSpec.describe TimezoneOptionsHelper, type: :helper do
  describe '#timezone_options' do
    let(:values) { helper.timezone_options.map(&:last) }

    it 'keeps the zones Rails names' do
      expect(values).to include('America/New_York', 'Europe/Berlin', 'Asia/Tokyo', 'Etc/UTC')
    end

    it 'adds IANA zones Rails does not name' do
      expect(values).to include('America/Vancouver', 'America/Edmonton', 'Europe/Kyiv')
    end

    it 'lists each zone once' do
      expect(values).to eq(values.uniq)
    end

    it 'adds the selected zone when no country uses it' do
      expect(helper.timezone_options('Etc/GMT+5').map(&:last)).to include('Etc/GMT+5')
    end

    it 'ignores a selected value that is not a timezone' do
      expect(helper.timezone_options('Invalid/Timezone').map(&:last)).not_to include('Invalid/Timezone')
    end

    it 'sorts by UTC offset and labels each zone with it' do
      offsets = values.map { |name| ActiveSupport::TimeZone[name].utc_offset }
      expect(offsets).to eq(offsets.sort)

      zone = ActiveSupport::TimeZone['Asia/Tokyo']
      expect(helper.timezone_options).to include(["(GMT#{zone.formatted_offset}) Asia/Tokyo", 'Asia/Tokyo'])
    end
  end
end
