# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ReverseGeocoding::Points::FetchData do
  subject(:fetch_data) { described_class.new(point.id).call }

  let(:point) do
    pt = create(:point)
    pt.update_columns(country_id: nil, country_name: nil, city: nil)
    pt.reload
  end

  before do
    configure_instance_geocoding
  end

  context 'when the geocoder name differs from the seeded Natural Earth name' do
    let!(:usa) { create(:country, name: 'United States of America', iso_a2: 'US', iso_a3: 'USA') }

    before do
      allow(Geocoder).to receive(:search).and_return(
        [double(city: 'Chicago', country: 'United States', data: {})]
      )
    end

    it 'resolves the country through the alias map' do
      expect { fetch_data }.to change { point.reload.country_id }.from(nil).to(usa.id)
    end

    it 'stores the canonical country name' do
      fetch_data

      expect(point.reload.read_attribute(:country_name)).to eq('United States of America')
    end
  end

  context 'when the geocoder result carries a country code' do
    let!(:usa) { create(:country, name: 'United States of America', iso_a2: 'US', iso_a3: 'USA') }

    before do
      allow(Geocoder).to receive(:search).and_return(
        [double(city: 'Chicago', country: 'United States', country_code: 'us', data: {})]
      )
    end

    it 'resolves by ISO code, which no naming scheme can break' do
      expect { fetch_data }.to change { point.reload.country_id }.from(nil).to(usa.id)
    end
  end

  context 'when the ISO code and the name point at different countries' do
    let!(:usa) { create(:country, name: 'United States of America', iso_a2: 'US', iso_a3: 'USA') }
    let!(:germany) { create(:country, name: 'Germany', iso_a2: 'DE', iso_a3: 'DEU') }

    before do
      allow(Geocoder).to receive(:search).and_return(
        [double(city: 'Berlin', country: 'United States', country_code: 'DE', data: {})]
      )
    end

    it 'trusts the ISO code over the name' do
      expect { fetch_data }.to change { point.reload.country_id }.from(nil).to(germany.id)
    end

    # A country border runs up to ~2 MB; reading it once per geocoded point
    # saturated the database uplink.
    it 'looks the country up without loading its border geometry' do
      country_queries = []
      collect = lambda do |*, payload|
        country_queries << payload[:sql] if payload[:sql].match?(/FROM "countries"/)
      end

      ActiveSupport::Notifications.subscribed(collect, 'sql.active_record') { fetch_data }

      expect(country_queries).to include(/"name" = /, /"iso_a2" = /)
      expect(country_queries.grep(/SELECT "countries"\.\*|"countries"\."geom"/)).to be_empty
    end
  end

  context 'when neither the code nor any name variant resolves' do
    before do
      allow(Geocoder).to receive(:search).and_return(
        [double(city: 'Nowhere', country: 'Atlantis', data: {})]
      )
      allow(Rails.logger).to receive(:warn)
    end

    it 'flags the unresolved name so operators can extend the alias map' do
      fetch_data

      expect(Rails.logger).to have_received(:warn).with(/"Atlantis"/)
    end

    it 'still records the geocoding result' do
      expect { fetch_data }.to change { point.reload.country_name }.to('Atlantis')
      expect(point.reload.country_id).to be_nil
    end
  end

  context 'when Geocoder returns city and country' do
    let!(:germany) do
      Country.find_by(name: 'Germany') || create(:country, name: 'Germany', iso_a2: 'DE', iso_a3: 'DEU')
    end

    before do
      allow(Geocoder).to receive(:search).and_return(
        [
          double(
            city: 'Berlin',
            country: 'Germany',
            data: {
              'address' => 'Address',
              'properties' => { 'countrycode' => 'DE' }
            }
          )
        ]
      )
    end

    context 'when point does not have city and country' do
      it 'updates point with city and country' do
        expect { fetch_data }.to change { point.reload.city }
          .from(nil).to('Berlin')
          .and change { point.reload.country_id }.from(nil).to(germany.id)
      end

      it 'finds existing country' do
        fetch_data
        country = point.reload.country
        expect(country.name).to eq('Germany')
        expect(country.iso_a2).to eq('DE')
        expect(country.iso_a3).to eq('DEU')
      end

      it 'updates point with geodata' do
        expect { fetch_data }.to change { point.reload.geodata }.from({}).to(
          'address' => 'Address',
          'properties' => { 'countrycode' => 'DE' }
        )
      end

      it 'calls Geocoder' do
        fetch_data

        expect(Geocoder).to have_received(:search).with([point.lat, point.lon])
      end

      described_class::WRITE_CONTENTION_ERRORS.each do |error_class|
        it "retries when the point update raises #{error_class}" do
          attempts = 0
          allow(Point).to receive(:find).with(point.id).and_return(point)
          allow(point).to receive(:update!).and_wrap_original do |method, *args|
            attempts += 1
            raise error_class, 'write contention' if attempts == 1

            method.call(*args)
          end
          service = described_class.new(point.id)
          allow(service).to receive(:sleep)

          expect { service.call }.to change { point.reload.city }.from(nil).to('Berlin')
          expect(attempts).to eq(2)
        end
      end

      it 'gives up after exhausting the retry budget and reports the failure' do
        allow(ExceptionReporter).to receive(:call)
        allow(Point).to receive(:find).with(point.id).and_return(point)
        allow(point).to receive(:update!).and_raise(ActiveRecord::QueryCanceled, 'write contention')
        service = described_class.new(point.id)
        allow(service).to receive(:sleep)

        service.call

        expect(point).to have_received(:update!).exactly(described_class::WRITE_MAX_RETRIES + 1).times
        expect(ExceptionReporter).to have_received(:call)
      end

      context 'when store_geodata? is disabled' do
        before do
          allow(DawarichSettings).to receive(:store_geodata?).and_return(false)
        end

        it 'does not store geodata' do
          expect { fetch_data }.not_to(change { point.reload.geodata })
        end

        it 'still updates city and country' do
          expect { fetch_data }.to change { point.reload.city }
            .from(nil).to('Berlin')
        end
      end
    end

    context 'when point has city and country' do
      let(:country) { create(:country, name: 'Test Country') }
      let(:point) do
        create(:point, :with_geodata, city: 'Test City', country_id: country.id, reverse_geocoded_at: Time.current)
      end

      before do
        allow(Geocoder).to receive(:search).and_return(
          [double(
            geodata: { 'address' => 'Address' },
            city: 'Berlin',
            country: 'Germany',
            data: {
              'address' => 'Address',
              'properties' => { 'countrycode' => 'DE' }
            }
          )]
        )
      end

      it 'does not update point' do
        expect { fetch_data }.not_to(change { point.reload.city })
      end

      it 'does not call Geocoder' do
        fetch_data

        expect(Geocoder).not_to have_received(:search)
      end
    end
  end

  context 'when the point moves while geocoding is in progress' do
    let(:new_coordinates) { [52.5, 13.4] }
    let(:new_location) { 'POINT(13.4 52.5)' }

    it 'discards the old response and geocodes the current coordinates' do
      original_coordinates = [point.lat, point.lon]
      queries = []

      allow(Geocoding::Search).to receive(:call) do |query:, **|
        queries << query
        if queries.one?
          Point.find(point.id).update!(lonlat: new_location)
          [double(city: 'Old city', country: nil, data: { 'location' => 'old' })]
        else
          [double(city: 'Berlin', country: nil, data: { 'location' => 'new' })]
        end
      end

      fetch_data

      expect(queries).to eq([original_coordinates, new_coordinates])
      expect(point.reload).to have_attributes(city: 'Berlin', geodata: { 'location' => 'new' })
      expect(point.reverse_geocoded_at).to be_present
    end

    it 'retries against current coordinates when the old lookup was empty' do
      queries = []
      allow(Geocoding::Search).to receive(:call) do |query:, **|
        queries << query
        if queries.one?
          Point.find(point.id).update!(lonlat: new_location)
          []
        else
          [double(city: 'Berlin', country: nil, data: {})]
        end
      end

      fetch_data

      expect(queries.last).to eq(new_coordinates)
      expect(point.reload.city).to eq('Berlin')
    end

    it 'stops after the retry budget when the point keeps moving' do
      attempts = 0
      allow(ExceptionReporter).to receive(:call)
      allow(Geocoding::Search).to receive(:call) do
        attempts += 1
        Point.find(point.id).update!(lonlat: "POINT(#{attempts} #{attempts})")
        [double(city: 'Stale city', country: nil, data: {})]
      end

      fetch_data

      expect(attempts).to eq(described_class::WRITE_MAX_RETRIES + 1)
      expect(point.reload.reverse_geocoded_at).to be_nil
      expect(ExceptionReporter).to have_received(:call).with(an_instance_of(ActiveRecord::StaleObjectError))
    end
  end

  context 'when Geocoder returns country name that does not exist in database' do
    before do
      allow(Geocoder).to receive(:search).and_return(
        [
          double(
            city: 'Paris',
            country: 'NonExistentCountry',
            data: {
              'address' => 'Address',
              'properties' => { 'city' => 'Paris' }
            }
          )
        ]
      )
    end

    it 'does not set country_id when country is not found' do
      expect { fetch_data }.to change { point.reload.city }
        .from(nil).to('Paris')

      expect(point.reload.country_id).to be_nil
    end
  end

  context 'when point has nil timestamp' do
    let(:point) { create(:point) }

    before do
      # Bypass validations to simulate legacy data with nil timestamp
      point.update_column(:timestamp, nil)
    end

    it 'skips geocoding without raising' do
      expect(Geocoder).not_to receive(:search)

      expect { fetch_data }.not_to raise_error
    end
  end

  context 'when point has nil lonlat' do
    let(:point) { create(:point) }

    before do
      point.update_column(:lonlat, nil)
    end

    it 'skips geocoding without raising' do
      expect(Geocoder).not_to receive(:search)

      expect { fetch_data }.not_to raise_error
    end
  end

  context 'when Geocoder returns an error' do
    before do
      allow(Geocoder).to receive(:search).and_return([double(city: nil, country: nil, data: { 'error' => 'Error' })])
    end

    it 'does not update point' do
      expect { fetch_data }.not_to(change { point.reload.city })
    end
  end

  context 'when an earlier over-limit refusal is still cooling down' do
    before do
      allow(ExceptionReporter).to receive(:call)
      Geocoding::Cooldown.start(Geocoding::Config.resolved_config)
    end

    it 'leaves the point ungeocoded without asking the provider or reporting the skip' do
      expect { fetch_data }.not_to raise_error

      expect(Geocoder).not_to have_received(:search)
      expect(point.reload.reverse_geocoded_at).to be_nil
      expect(ExceptionReporter).not_to have_received(:call)
    end

    it 'leaves an already geocoded point as it is when a forced lookup is skipped' do
      geocoded_at = 1.day.ago.change(usec: 0)
      point.update_columns(reverse_geocoded_at: geocoded_at)

      described_class.new(point.id, force: true).call

      expect(point.reload.reverse_geocoded_at).to eq(geocoded_at)
    end
  end

  context 'when the provider refuses a forced lookup as over its limit' do
    before do
      allow(ExceptionReporter).to receive(:call)
      allow(Geocoder).to receive(:search).and_raise(Geocoder::OverQueryLimitError)
      point.update_columns(reverse_geocoded_at: 1.day.ago.change(usec: 0))
    end

    it 'leaves the point as it is and still reports the refusal' do
      expect { described_class.new(point.id, force: true).call }.not_to(change { point.reload.reverse_geocoded_at })

      expect(ExceptionReporter).to have_received(:call)
    end
  end

  context 'when the geocoder provider is temporarily unavailable' do
    before do
      allow(ExceptionReporter).to receive(:call)
      allow(Rails.logger).to receive(:warn)
      allow(Geocoder).to receive(:search).and_raise(Geocoder::LookupTimeout.new('execution expired'))
    end

    it 'does not report a handled provider outage as an application exception' do
      expect { fetch_data }.not_to raise_error
      expect(ExceptionReporter).not_to have_received(:call)
      expect(Rails.logger).to have_received(:warn).with(/Reverse geocoding provider error for point #{point.id}/)
    end
  end

  context 'when the geocoder provider is unreachable' do
    before do
      allow(ExceptionReporter).to receive(:call)
      allow(Rails.logger).to receive(:warn)
    end

    it 'does not report a refused connection as an application exception' do
      allow(Geocoder).to receive(:search).and_raise(Errno::ECONNREFUSED)

      expect { fetch_data }.not_to raise_error
      expect(ExceptionReporter).not_to have_received(:call)
      expect(Rails.logger).to have_received(:warn).with(/Reverse geocoding provider error for point #{point.id}/)
    end

    it 'does not report an unresolvable hostname as an application exception' do
      allow(Geocoder).to receive(:search).and_raise(SocketError)

      expect { fetch_data }.not_to raise_error
      expect(ExceptionReporter).not_to have_received(:call)
      expect(Rails.logger).to have_received(:warn).with(/Reverse geocoding provider error for point #{point.id}/)
    end
  end

  context 'when the geocoder provider returns an invalid response' do
    before do
      allow(ExceptionReporter).to receive(:call)
      allow(Rails.logger).to receive(:warn)
      allow(Geocoder).to receive(:search).and_raise(Geocoder::ResponseParseError.new('bad gateway'))
    end

    it 'does not report a handled provider response as an application exception' do
      expect { fetch_data }.not_to raise_error
      expect(ExceptionReporter).not_to have_received(:call)
      expect(Rails.logger).to have_received(:warn).with(/Reverse geocoding provider error for point #{point.id}/)
    end
  end

  context 'when the geocoder is misconfigured rather than briefly unavailable' do
    [Geocoder::InvalidApiKey, Geocoder::ConfigurationError, Geocoder::OverQueryLimitError].each do |error_class|
      it "still reports #{error_class} so the outage is not silent" do
        allow(ExceptionReporter).to receive(:call)
        allow(Geocoder).to receive(:search).and_raise(error_class.new('misconfigured'))

        expect { fetch_data }.not_to raise_error
        expect(ExceptionReporter).to have_received(:call)
      end
    end
  end

  context 'when the geocoder provider closes the TLS connection unexpectedly' do
    before do
      allow(ExceptionReporter).to receive(:call)
      allow(Rails.logger).to receive(:warn)
      allow(Geocoder).to receive(:search).and_raise(OpenSSL::SSL::SSLError.new('unexpected eof while reading'))
    end

    it 'does not report a handled provider connection failure as an application exception' do
      expect { fetch_data }.not_to raise_error
      expect(ExceptionReporter).not_to have_received(:call)
      expect(Rails.logger).to have_received(:warn).with(/Reverse geocoding provider error for point #{point.id}/)
    end
  end

  context 'when the geocoder TLS failure is not transient' do
    let(:error) { OpenSSL::SSL::SSLError.new('certificate verify failed') }

    before do
      allow(ExceptionReporter).to receive(:call)
      allow(Geocoder).to receive(:search).and_raise(error)
    end

    it 'reports the application exception' do
      expect { fetch_data }.not_to raise_error
      expect(ExceptionReporter).to have_received(:call).with(error)
    end
  end
end
