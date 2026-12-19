# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Users::DigestsMailer, type: :mailer do
  describe '#year_end_digest' do
    let(:user) { create(:user, email: 'test@example.com') }
    let(:digest) do
      create(:users_digest, user: user, year: 2025,
                            all_time_stats: { 'total_countries' => 40, 'total_cities' => 300,
                                              'total_distance' => '9000000' })
    end
    let(:mail) { described_class.with(user: user, digest: digest).year_end_digest }
    let(:html) { mail.html_part.body.decoded }
    let(:text) { mail.text_part.body.decoded }
    let(:page) { Nokogiri::HTML(html) }

    before { allow(SvgRasterizer).to receive(:call).and_return('PNG') }

    it 'sends to the user with the expected subject' do
      expect(mail.to).to eq [user.email]
      expect(mail.subject).to include '2025 Year in Review'
    end

    it 'puts the private passport before the detailed numbers in both formats' do
      cta = I18n.t('wrapped.nudge.cta')
      expect(page.at_css('img').parent['href']).to eq(users_digest_wrapped_url(2025))
      expect(html.index(cta)).to be < html.index('data-block="numbers"')
      expect(text.index(cta)).to be < text.index(I18n.t('wrapped.email.numbers.heading', year: 2025))
    end

    it 'shows yearly counts, not all-time ones, in the numbers block' do
      numbers = page.at_css('[data-block="numbers"]').text

      expect(numbers).to include('3')
      expect(numbers).to include('5')
      expect(numbers).not_to include('40')
      expect(numbers).not_to include('300')
    end

    it 'uses the card count in both parts and omits a smaller all-time country total' do
      create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA')
      digest.update!(toponyms: [{ 'country' => 'Germany', 'cities' => [] }],
                     travel_patterns: { 'visited_country_codes' => %w[DE FR] },
                     all_time_stats: { 'total_countries' => 1, 'total_cities' => 300 })

      expect(page.at_css('[data-block="numbers"]').text).to match(/2\s+Countries/)
      expect(text).to match(/Countries: 2$/)
      expect(page.at_css('[data-block="all-time"]').text).not_to include('Countries')
      expect(text).not_to match(/Countries: 1$/)
    end

    it 'omits an incomparable name-only change when map codes add another country' do
      create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA')
      digest.update!(toponyms: [{ 'country' => 'Germany', 'cities' => [] }],
                     travel_patterns: { 'visited_country_codes' => %w[DE FR] },
                     year_over_year: { 'previous_year' => 2024, 'distance_change_percent' => 5,
                                       'countries_change' => 0 })

      expect(page.at_css('[data-block="year-over-year"]').text).not_to include('Countries')
      expect(text).not_to match(/Countries: 0$/)
      expect(Users::Digests::Wrapped::Passport.new(digest, distance_unit: 'km').year_over_year[:countries]).to be_nil
    end

    it 'compares with the previous passport when a country appeared there only by code' do
      germany = [{ 'country' => 'Germany', 'cities' => [] }]
      create(:country, name: 'France', iso_a2: 'FR', iso_a3: 'FRA')
      create(:users_digest, user:, year: 2024, toponyms: germany,
                            travel_patterns: { 'visited_country_codes' => %w[DE FR] })
      digest.update!(toponyms: germany, year_over_year: { 'previous_year' => 2024, 'distance_change_percent' => 5,
                                                         'countries_change' => 0, 'cities_change' => 0 })

      expect(text).to match(/Countries: -1$/)
      expect(Users::Digests::Wrapped::Passport.new(digest, distance_unit: 'km').year_over_year[:countries]).to eq('-1')
    end

    it 'puts the all-time totals in their own labelled block' do
      all_time = page.at_css('[data-block="all-time"]').text

      expect(all_time).to include('40')
      expect(all_time).to include('300')
      expect(text).to match(/All-time totals/i)
    end

    it 'links sharing to the Wrapped page, not the public URL' do
      expect(html).to include(users_digest_wrapped_url(2025))
      expect(text).to include(users_digest_wrapped_url(2025))
      expect(html).not_to include(shared_users_digest_url(digest.sharing_uuid))
      expect(text).not_to include(shared_users_digest_url(digest.sharing_uuid))
    end

    it 'attaches the passport spread inline' do
      expect(mail.attachments.map(&:filename)).to eq(['wrapped.png'])
      expect(mail.attachments.first).to be_inline
      expect(html).to include("cid:#{mail.attachments.first.cid}")
    end

    it 'renders the passport spread at 1140x850' do
      mail.html_part

      expect(SvgRasterizer).to have_received(:call).with(anything, width: 1140, height: 850)
    end

    it 'includes the email-digests unsubscribe anchor in both parts' do
      expect(html).to include('email-digests')
      expect(text).to include('email-digests')
    end

    it 'shows private details: first-time places, city names and time per country' do
      expect(page.at_css('[data-block="first-time"]').text).to include('Spain', 'Madrid')
      expect(page.at_css('[data-block="top-cities"]').text).to include('Berlin')
      expect(page.at_css('[data-block="top-countries"]').text).to include('Germany', '7d')
      expect(text).to include('Berlin')
    end

    it 'draws the monthly bars as table cells, not ASCII' do
      months = page.css('[data-block="monthly"] td[width="36"]').map(&:text)

      expect(months).to eq I18n.t('date.abbr_month_names').compact
      expect(page.css('[data-block="monthly"] td[bgcolor]').size).to eq 12
      expect(html).not_to include('█')
      expect(text).not_to include('█')
    end

    it 'shows the comparison with the previous year' do
      expect(page.at_css('[data-block="year-over-year"]').text).to include('2023', '+15%')
    end

    it 'shows country and city changes as signed counts, not percentages' do
      rows = page.css('[data-block="year-over-year"] tr').to_h { |row| row.css('td').map { |cell| cell.text.strip } }

      expect(rows['Countries']).to eq '+1'
      expect(rows['Cities']).to eq '+2'
      expect(rows['Distance']).to eq '+15%'
      expect(text).to match(/Countries: \+1$/)
      expect(text).to match(/Cities: \+2$/)
      expect(text).not_to match(/Countries: \+1%/)
    end

    it 'does not wrap long words with fixed widths that break narrow screens' do
      expect(html).to include('overflow-wrap')
      expect(html).to include('max-width: 600px')
    end

    context 'when the digest has no optional data' do
      let(:digest) do
        create(:users_digest, user: user, year: 2025, monthly_distances: {}, toponyms: [],
                              time_spent_by_location: {}, first_time_visits: {}, year_over_year: {},
                              all_time_stats: {}, travel_patterns: {})
      end

      it 'omits every empty section' do
        %w[first-time top-countries top-cities monthly transport year-over-year all-time].each do |block|
          expect(page.at_css("[data-block=\"#{block}\"]")).to be_nil, "expected #{block} to be omitted"
        end
        expect(page.at_css('[data-block="numbers"]')).to be_present
        expect(mail.attachments).to be_empty
        expect(html).not_to include(users_digest_wrapped_url(2025))
        expect(text).not_to include(users_digest_wrapped_url(2025))
      end
    end

    context 'with many first-time cities' do
      let(:digest) do
        cities = (1..15).map { |i| "Town#{i}" }
        toponyms = [{ 'country' => 'Germany', 'cities' => cities.map { |city| { 'city' => city } } }]
        create(:users_digest, user:, year: 2025, toponyms:, first_time_visits: { 'cities' => cities })
      end

      it 'lists the first twelve and counts the rest' do
        block = page.at_css('[data-block="first-time"]').text

        expect(block).to include('Town12', '+3 more')
        expect(block).not_to include('Town13')
        expect(text).to include('+3 more')
      end
    end

    context 'with a transport split' do
      let(:digest) do
        create(:users_digest, user: user, year: 2025,
                              travel_patterns: { 'activity_breakdown' => {
                                'walking' => { 'percentage' => 40 }, 'driving' => { 'percentage' => 60 },
                                'stationary' => { 'percentage' => 90 }
                              } })
      end

      it 'lists the modes by share and leaves out stationary' do
        block = page.at_css('[data-block="transport"]').text

        expect(block.index('Driving')).to be < block.index('Walking')
        expect(block).not_to include('Stationary')
      end
    end

    context 'when the card render raises' do
      before { allow(SvgRasterizer).to receive(:call).and_raise(Timeout::Error) }

      it 'still renders the mail without the image' do
        expect(mail.attachments).to be_empty
        expect(html).not_to include('<img')
        expect(page.at_css('[data-block="numbers"]')).to be_present
      end
    end

    context 'when the user prefers kilometers' do
      let(:digest) do
        create(:users_digest, user: user, year: 2025, distance: 500_000,
                              monthly_distances: { '1' => 50_000, '2' => 100_000 })
      end

      it 'converts the distances from meters to km' do
        expect(page.at_css('[data-block="numbers"]').text).to match(/500\s+km/)
        expect(text).to match(/500\s+km/)
        expect(page.at_css('[data-block="monthly"]').text).to match(/100\s+km/)
        expect(html).not_to match(/50,?000\s+km/)
      end
    end

    context 'when the user prefers miles' do
      let(:user) do
        create(:user, email: 'test@example.com', settings: { 'maps' => { 'distance_unit' => 'mi' } })
      end
      let(:digest) { create(:users_digest, user: user, year: 2025, distance: 1_609_340) }

      it 'converts the distances from meters to mi' do
        expect(page.at_css('[data-block="numbers"]').text).to match(/1,000\s+mi/)
        expect(text).to match(/1,000\s+mi/)
      end
    end

    describe 'full-history upsell' do
      let(:upsell_title) { I18n.t('wrapped.email.upsell.title') }

      it 'is offered to restricted users on Cloud, linking to the in-app upgrade route' do
        allow(user).to receive(:full_access?).and_return(false)
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)

        expect(html).to include(upsell_title)
        expect(text).to include(upsell_title)
        href = page.at_css('[data-block="upsell"] a')['href']
        expect(href).to eq trial_upgrade_url(plan: 'pro', utm_source: 'email', utm_medium: 'email',
                                             utm_campaign: 'wrapped_2026', utm_content: 'upgrade')
        expect(href).not_to include('token=')
        expect(text).to include(href)
      end

      it 'is not offered to users with full access' do
        allow(user).to receive(:full_access?).and_return(true)
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)

        expect(html).not_to include(upsell_title)
        expect(text).not_to include(upsell_title)
      end

      it 'is never offered on self-hosted' do
        allow(user).to receive(:full_access?).and_return(false)
        allow(DawarichSettings).to receive(:self_hosted?).and_return(true)

        expect(html).not_to include(upsell_title)
        expect(text).not_to include(upsell_title)
      end
    end
  end

  describe '#monthly_digest' do
    let(:user) { create(:user, email: 'test@example.com') }
    let(:digest) do
      create(:users_digest,
             user: user,
             year: 2026, month: 3, period_type: :monthly,
             distance: 312,
             monthly_distances: { '1' => 10, '2' => 20, '3' => 312 },
             time_spent_by_location: { 'countries' => [], 'cities' => [] },
             first_time_visits: { 'countries' => [], 'cities' => [] },
             year_over_year: {})
    end
    let(:mail) { Users::DigestsMailer.with(user: user, digest: digest).monthly_digest }

    it 'sends to the user with the expected subject' do
      expect(mail.to).to eq [user.email]
      expect(mail.subject).to include('March 2026')
      expect(mail.subject).to include('in review')
    end

    it 'renders ASCII content in both HTML and text parts' do
      expect(mail.html_part.body.to_s).to include('OVERVIEW')
      expect(mail.text_part.body.to_s).to include('OVERVIEW')
      expect(mail.html_part.body.to_s).to include('email-digests')
    end

    it 'tags outbound links with monthly_digest UTM parameters in both parts' do
      [mail.html_part.body.to_s, mail.text_part.body.to_s].each do |body|
        expect(body).to include('utm_source=email')
        expect(body).to include('utm_medium=email')
        expect(body).to include('utm_campaign=monthly_digest')
        expect(body).to include('utm_content=view_insights')
        expect(body).to include('utm_content=manage_preferences')
      end
    end

    context 'when monthly_distances is stored as Array of [day, distance] pairs (pre-normalization data)' do
      let(:digest) do
        create(:users_digest,
               user: user, year: 2026, month: 3, period_type: :monthly,
               distance: 312,
               monthly_distances: [[1, 10], [2, 20], [3, 40], [4, 80], [5, 312]],
               time_spent_by_location: { 'countries' => [], 'cities' => [] },
               first_time_visits: { 'countries' => [], 'cities' => [] },
               year_over_year: {})
      end

      it 'renders a real sparkline (not a single flat block)' do
        # Bug regression: when monthly_distances is an Array of integer-indexed pairs and the
        # template uses string-key lookup, every lookup returns nil and the sparkline collapses.
        # After normalization the template must produce 5 non-zero chars in the sparkline.
        # Use the plain-text part so we don't have to strip HTML (and avoid CodeQL's
        # "incomplete HTML sanitization" warning for a test-only regex).
        text = mail.text_part.body.to_s
        sparkline_section = text[/DAILY DISTANCE\n([^\n]+)/, 1]
        expect(sparkline_section).not_to be_nil
        chars = sparkline_section.scan(/[▁▂▃▄▅▆▇█]/)
        expect(chars.size).to eq 5
      end
    end

    context 'when year_over_year["distance_change_percent"] is -100 (full drop from prior period)' do
      let(:digest) do
        create(:users_digest,
               user: user, year: 2026, month: 3, period_type: :monthly,
               distance: 0,
               monthly_distances: { '1' => 0 },
               time_spent_by_location: { 'countries' => [], 'cities' => [] },
               first_time_visits: { 'countries' => [], 'cities' => [] },
               year_over_year: { 'distance_change_percent' => -100 })
      end

      it 'does not raise FloatDomainError when rendering' do
        # Bug regression: `@digest.distance / (1 + pct/100)` with pct=-100 yields Infinity
        # then NaN.round → FloatDomainError. ascii_trend_from_pct must guard this.
        expect { mail.html_part.body.to_s }.not_to raise_error
        expect { mail.text_part.body.to_s }.not_to raise_error
      end
    end

    context 'when the user prefers kilometers' do
      let(:user) { create(:user, email: 'test@example.com') }
      let(:digest) do
        create(:users_digest,
               user: user, year: 2026, month: 3, period_type: :monthly,
               distance: 312_000,
               monthly_distances: { '1' => 10_000, '2' => 20_000, '3' => 312_000 },
               time_spent_by_location: { 'countries' => [], 'cities' => [] },
               first_time_visits: { 'countries' => [], 'cities' => [] },
               year_over_year: {})
      end

      it 'converts the total distance from meters to km' do
        expect(mail.html_part.body.to_s).to match(/Distance\s+312\s+km/)
        expect(mail.text_part.body.to_s).to match(/Distance\s+312\s+km/)
      end

      it 'converts weekday bar values from meters to km' do
        expect(mail.html_part.body.to_s).not_to match(/\b312000 km\b/)
      end
    end

    context 'when the user starts weeks on Sunday' do
      let(:user) { create(:user, email: 'test@example.com', settings: { 'first_day_of_week' => 'sunday' }) }
      let(:digest) do
        create(:users_digest,
               user: user, year: 2026, month: 3, period_type: :monthly,
               distance: 10_000,
               monthly_distances: { '1' => 10_000, '2' => 4_000 },
               time_spent_by_location: { 'countries' => [], 'cities' => [] },
               first_time_visits: { 'countries' => [], 'cities' => [] },
               year_over_year: {})
      end

      it 'lists the weekly pattern from Sunday' do
        expect(mail.text_part.body.to_s).to match(/^Sun\s+█+\s+10 km\nMon\s+█+\s+4 km$/)
        expect(mail.html_part.body.to_s).to match(/Sun\s+█+\s+10 km\nMon\s+█+\s+4 km/)
      end
    end

    context 'when the user prefers miles' do
      let(:user) do
        create(:user, email: 'test@example.com',
                      settings: { 'maps' => { 'distance_unit' => 'mi' } })
      end
      let(:digest) do
        create(:users_digest,
               user: user, year: 2026, month: 3, period_type: :monthly,
               distance: 1_609_340,
               monthly_distances: { '1' => 1_609_340 },
               time_spent_by_location: { 'countries' => [], 'cities' => [] },
               first_time_visits: { 'countries' => [], 'cities' => [] },
               year_over_year: {})
      end

      it 'converts the total distance from meters to mi' do
        expect(mail.html_part.body.to_s).to match(/Distance\s+1,000\s+mi/)
        expect(mail.text_part.body.to_s).to match(/Distance\s+1,000\s+mi/)
      end
    end
  end

  describe '#wrapped_ready' do
    let(:user) { create(:user, email: 'test@example.com') }
    let(:digest) { create(:users_digest, user:, year: 2026) }
    let(:mail) { described_class.with(user:, digest:).wrapped_ready }
    let(:html) { mail.html_part.body.to_s }

    before { allow(SvgRasterizer).to receive(:call).and_return('PNG') }

    it 'sends to the user with the year in the subject' do
      expect(mail.to).to eq [user.email]
      expect(mail.subject).to eq I18n.t('wrapped.nudge.subject', year: 2026)
    end

    it 'attaches the passport spread inline as wrapped.png' do
      expect(mail.attachments.size).to eq 1
      expect(mail.attachments.first.filename).to eq 'wrapped.png'
      expect(mail.attachments.first).to be_inline
      expect(html).to include("cid:#{mail.attachments.first.cid}")
    end

    it 'renders the passport spread at 1140x850' do
      mail.html_part

      expect(SvgRasterizer).to have_received(:call).with(anything, width: 1140, height: 850)
    end

    it 'shows localized travel facts even when images are blocked' do
      user.update!(settings: user.settings.merge('locale' => 'ru'))
      title = 'Ваш паспорт путешествий за 2026 год готов'
      expect(mail.subject).to include(title)
      [html, mail.text_part.body.decoded].each do |body|
        expect(body).to include(title, '500 км · 3 страны · 5 городов', 'Открыть паспорт путешествий')
        expect(body).not_to include(digest.sharing_uuid)
      end
    end

    it 'respects hidden fields in the reminder text and the attachment' do
      digest.update_wrapped_visibility!('distance' => false, 'counts' => false, 'map' => false)
      [html, mail.text_part.body.decoded].each do |body|
        expect(body).not_to include('500 km', '3 countries', '5 cities')
        expect(body).to include(I18n.t('wrapped.nudge.cta'))
      end
      expect(SvgRasterizer).to have_received(:call) do |svg, **_size|
        expect(svg).not_to include('500 km', '500KM', '3C&lt;5T', 'data-code=')
      end
    end

    it 'links the button to the Wrapped page in both parts' do
      url = Rails.application.routes.url_helpers.users_digest_wrapped_url(2026, host: 'localhost:3000')

      expect(html).to include('/users/digests/2026/wrapped')
      expect(mail.text_part.body.to_s).to include('/users/digests/2026/wrapped')
      expect(url).to include('/users/digests/2026/wrapped')
    end

    context 'when the card render raises' do
      before { allow(SvgRasterizer).to receive(:call).and_raise(Timeout::Error) }

      it 'still renders the mail with the button and no image' do
        expect(mail.attachments).to be_empty
        expect(html).not_to include('<img')
        expect(html).to include('500 km · 3 countries · 5 cities', '/users/digests/2026/wrapped')
      end
    end
  end
end
