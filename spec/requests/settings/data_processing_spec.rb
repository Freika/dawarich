# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Settings: Data processing', type: :request do
  let(:user) { create(:user) }

  before do
    sign_in user
    # The cache database outlives the test database, so a key left behind by
    # another run with the same user id would make a queue look busy.
    Rails.cache.delete("recalculation_pending:#{user.id}")
    Rails.cache.delete("anomaly_backfill_pending:#{user.id}")
  end

  def page_html
    Nokogiri::HTML(response.body)
  end

  describe 'GET /settings/data_processing' do
    it 'shows the current track, GPS, city and transportation settings' do
      user.update!(settings: user.settings.merge('minutes_between_routes' => 45, 'gps_accuracy_threshold' => 80))

      get settings_data_processing_path

      expect(page_html.at_css('input[name="settings[minutes_between_routes]"]')['value']).to eq('45')
      expect(page_html.at_css('input[name="settings[gps_accuracy_threshold]"]')['value']).to eq('80')
      expect(page_html.at_css('input[name="settings[min_minutes_spent_in_city]"]')).to be_present
      expect(page_html.css('[data-testid="enabled-modes-fieldset"] input[type=checkbox]')).not_to be_empty
      expect(page_html.at_css('[data-testid="reclassify-history-button"]')).to be_present
    end

    it 'is a tab in the settings navigation' do
      get settings_general_index_path

      expect(page_html.css('nav a.tab').map { _1['href'] }).to include(settings_data_processing_path)
    end
  end

  describe 'day trip detection' do
    before { allow(Trips::DetectJob).to receive(:schedule) }

    def save_rules(**rules)
      patch settings_data_processing_path, params: { settings: { day_trips: rules } }
    end

    it 'starts disabled and checks the Work tag by default' do
      tag = Tag.work_tag!(user)
      get settings_data_processing_path
      expect(page_html.at_css('#settings_day_trips_enabled')).not_to be_nil
      expect(page_html.at_css('#settings_day_trips_enabled')['checked']).to be_nil
      expect(page_html.at_css('#settings_day_trips_distance_km')['value']).to eq('30')
      expect(page_html.at_css('#settings_day_trips_hours')['value']).to eq('4')
      expect(page_html.at_css("#settings_day_trips_excluded_tag_ids_#{tag.id}")['checked']).to be_present
    end

    it 'only stores owned tags and schedules once for an effective change' do
      tag = create(:tag, user:)
      other = create(:tag)
      2.times { save_rules(enabled: '1', hours: '3', distance_km: '45', excluded_tag_ids: ['', tag.id, other.id]) }
      expect(user.reload.settings['day_trips']).to eq(
        'enabled' => true, 'distance_km' => 45, 'hours' => 3, 'excluded_tag_ids' => [tag.id]
      )
      expect(Trips::DetectJob).to have_received(:schedule).with(user.id).once
    end

    it 'keeps valid thresholds on malformed input and honors the main feature toggle' do
      user.update!(settings: user.settings.merge('trip_detection_enabled' => false))
      save_rules(enabled: '1', hours: '6', distance_km: '55')
      save_rules(hours: '24', distance_km: '7x')
      expect(user.reload.settings['day_trips']).to include('hours' => 6, 'distance_km' => 55)
      expect(Trips::DetectJob).not_to have_received(:schedule)
    end
  end

  describe 'trip detection duration' do
    before { allow(Trips::DetectJob).to receive(:schedule) }

    def save_limit(days)
      patch settings_data_processing_path, params: { settings: { trip_detection_max_days: days } }
    end

    it 'shows the default and schedules a search only on an effective change' do
      user.update!(settings: user.settings.merge('trip_detection_long_absence' => true))
      get settings_data_processing_path
      input = page_html.at_css('input[name="settings[trip_detection_max_days]"]')
      expect(%w[value min max].map { |key| input[key] }).to eq(%w[90 1 365])

      save_limit('90')
      expect(user.reload.safe_settings.trip_detection_long_absence?).to be(true)
      save_limit('180')
      expect(user.reload.settings['trip_detection_max_days']).to eq(180)
      expect(user.safe_settings.trip_detection_long_absence?).to be(false)
      save_limit('180')
      expect(Trips::DetectJob).to have_received(:schedule).with(user.id).once
      get settings_data_processing_path
      expect(page_html.at_css('input[name="settings[trip_detection_max_days]"]')['value']).to eq('180')
    end

    it 'retains the saved duration for invalid input' do
      user.update!(settings: user.settings.merge('trip_detection_max_days' => 135))
      ['', '0', '-1', '366', '10abc', '1.5', '1e2'].each do |raw|
        save_limit(raw)
        expect(user.reload.safe_settings.trip_detection_max_days).to eq(135)
      end
      expect(Trips::DetectJob).not_to have_received(:schedule)
    end

    it 'saves the limit without starting a search when trip detection is off' do
      user.update!(settings: user.settings.merge('trip_detection_enabled' => false))
      save_limit('365')
      expect(user.reload.safe_settings.trip_detection_max_days).to eq(365)
      expect(Trips::DetectJob).not_to have_received(:schedule)
    end
  end

  describe 'PATCH /settings/data_processing' do
    it 'stores numbers and switches with the types the map reads' do
      patch settings_data_processing_path, params: {
        settings: { meters_between_routes: '700', minutes_between_routes: '40', split_tracks_at_midnight: '1',
                    gps_filtering_enabled: '0', gps_accuracy_filter_enabled: '1', gps_accuracy_threshold: '60',
                    min_minutes_spent_in_city: '90' }
      }

      settings = user.reload.settings
      expect(settings).to include('meters_between_routes' => 700, 'minutes_between_routes' => 40,
                                  'split_tracks_at_midnight' => true, 'gps_filtering_enabled' => false,
                                  'gps_accuracy_filter_enabled' => true, 'gps_accuracy_threshold' => 60,
                                  'min_minutes_spent_in_city' => 90)
      expect(response).to redirect_to(settings_data_processing_path)
    end

    it 'keeps the stored number when a field is sent empty or not a positive number' do
      user.update!(settings: user.settings.merge('min_minutes_spent_in_city' => 45, 'meters_between_routes' => 800))

      patch settings_data_processing_path,
            params: { settings: { min_minutes_spent_in_city: '', meters_between_routes: 'abc' } }

      expect(user.reload.settings).to include('min_minutes_spent_in_city' => 45, 'meters_between_routes' => 800)
    end

    it 'accepts a value saved earlier through the API that is off the form step' do
      user.update!(settings: user.settings.merge('gps_accuracy_threshold' => 75, 'min_minutes_spent_in_city' => 7))

      get settings_data_processing_path

      %w[gps_accuracy_threshold min_minutes_spent_in_city].each do |name|
        expect(page_html.at_css("input[name='settings[#{name}]']")['step']).to eq('1')
      end
    end

    it 'saves track and transportation settings in one submit' do
      patch settings_data_processing_path,
            params: { settings: { minutes_between_routes: '50', enabled_transportation_modes: ['', 'walking'] } }

      expect(user.reload.settings).to include('minutes_between_routes' => 50,
                                              'enabled_transportation_modes' => ['walking'])
    end

    it 'saves the detected transportation modes and starts the re-classification' do
      patch settings_data_processing_path,
            params: { settings: { enabled_transportation_modes: ['', 'walking', 'cycling'] } }

      expect(user.reload.settings['enabled_transportation_modes']).to contain_exactly('walking', 'cycling')
      expect(TransportationModes::UserReclassifyJob).to have_been_enqueued.with(user.id)
    end

    it 'saves the other settings while a re-classification runs, when the modes are unchanged' do
      status = Tracks::TransportationRecalculationStatus.new(user.id)
      status.start(total_tracks: 1)
      modes = user.safe_settings.enabled_transportation_modes

      patch settings_data_processing_path,
            params: { settings: { minutes_between_routes: '55', enabled_transportation_modes: ['', *modes.reverse] } }

      expect(user.reload.settings['minutes_between_routes']).to eq(55)
    ensure
      Rails.cache.delete(status.send(:cache_key))
    end

    it 'refuses to switch off every transportation mode' do
      before_modes = user.safe_settings.enabled_transportation_modes

      patch settings_data_processing_path, params: { settings: { enabled_transportation_modes: [''] } }

      expect(user.reload.safe_settings.enabled_transportation_modes).to eq(before_modes)
      expect(flash[:alert]).to eq(I18n.t('services.users.settings_updater.enable_at_least_one_transportation_mode'))
    end
  end

  describe 'visit detection' do
    it 'shows the visit fields and the full-history re-detection' do
      get settings_data_processing_path

      expect(page_html.at_css('input[name="settings[visit_radius_meters]"]')['value']).to eq('100')
      redetect = "form[action='#{visits_redetections_path}'] [data-testid=visit-redetection-button]"
      expect(page_html.at_css(redetect)).to be_present
    end

    it 'saves the three visit keys' do
      patch settings_data_processing_path, params: {
        settings: { visit_radius_meters: '75', visit_min_points: '4', visit_min_duration_minutes: '7' }
      }

      settings = user.reload.safe_settings
      expect([settings.visit_radius_meters, settings.visit_min_points, settings.visit_min_duration_minutes])
        .to eq([75, 4, 7])
    end

    it 'stores only the visit key that was sent' do
      user.update!(settings: { 'timezone' => 'Europe/Berlin' })

      patch settings_data_processing_path, params: { settings: { visit_radius_meters: 75 } }

      expect(user.reload.settings).to eq('timezone' => 'Europe/Berlin', 'visit_radius_meters' => 75)
    end

    it 'keeps a setting another process wrote while the page was saving' do
      allow(Users::SettingsUpdater).to receive(:new).and_wrap_original do |original, *args|
        updater = original.call(*args)
        allow(updater).to receive(:call).and_wrap_original do |call|
          call.call.tap do
            User.where(id: user.id)
                .update_all(['settings = settings || ?::jsonb', { 'written_elsewhere' => 1 }.to_json])
          end
        end
        updater
      end

      patch settings_data_processing_path, params: { settings: { visit_radius_meters: 75 } }

      expect(user.reload.settings).to include('written_elsewhere' => 1, 'visit_radius_meters' => 75)
    end

    it 'is no longer a tab of its own' do
      get settings_general_index_path

      expect(page_html.css('nav a.tab').map { _1['href'] }).not_to include(settings_visits_path)
    end
  end

  describe 'POST /settings/data_processing/recalculate' do
    it 'queues one recalculation of tracks, stats and digests' do
      expect do
        post recalculate_settings_data_processing_path
        post recalculate_settings_data_processing_path
      end.to have_enqueued_job(Users::RecalculateDataJob).with(user.id, year: nil).exactly(:once)
    end

    it 'can rebuild only the tracks of one year' do
      expect { post recalculate_settings_data_processing_path, params: { only: 'tracks', year: '2025' } }
        .to have_enqueued_job(Users::RecalculateDataJob).with(user.id, year: 2025, only: 'tracks')
    end

    it 'rebuilds everything when the choice is not one it knows' do
      expect { post recalculate_settings_data_processing_path, params: { only: 'points', year: 'soon' } }
        .to have_enqueued_job(Users::RecalculateDataJob).with(user.id, year: nil)
    end
  end

  describe 'POST /settings/data_processing/detect_trips' do
    it 'looks for trips in the whole history' do
      expect { post detect_trips_settings_data_processing_path }.to have_enqueued_job(Trips::DetectJob).with(user.id)
      expect(response).to redirect_to(settings_data_processing_path)
    end

    it 'does nothing while trip detection is off' do
      user.update!(settings: user.settings.merge('trip_detection_enabled' => false))

      expect { post detect_trips_settings_data_processing_path }.not_to have_enqueued_job(Trips::DetectJob)
      expect(flash[:alert]).to be_present
    end
  end

  describe 'POST /settings/data_processing/reapply_anomaly_filter' do
    it 'queues one re-evaluation of past points' do
      expect do
        post reapply_anomaly_filter_settings_data_processing_path
        post reapply_anomaly_filter_settings_data_processing_path
      end.to have_enqueued_job(Points::AnomalyBackfillUserJob).with(user.id, reset: true).exactly(:once)
    end
  end

  context 'with a Lite plan on Dawarich Cloud' do
    let(:user) { create(:user, :lite_plan, status: :active, skip_auto_trial: true) }

    before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

    it 'does not queue the heavy rebuilds, as the API does not either' do
      expect do
        post recalculate_settings_data_processing_path
        post reapply_anomaly_filter_settings_data_processing_path
      end.not_to have_enqueued_job
      expect(flash[:alert]).to eq(I18n.t('controllers.application.this_feature_requires_a_pro_plan'))
    end

    it 'shows both rebuild buttons as unavailable and says why' do
      get settings_data_processing_path

      buttons = page_html.css('[data-testid="recalculate-button"], [data-testid="reapply-anomaly-filter-button"]')
      expect(buttons.size).to eq(2)
      expect(buttons.map { _1['disabled'] }).to all(be_present)
      reasons = buttons.map { page_html.at_css("##{_1['aria-describedby']}")&.text }
      expect(reasons).to all(eq(I18n.t('settings.data_processing.show.rebuilds_need_pro')))
    end
  end

  describe 'the map panel' do
    it 'no longer holds data processing settings and points to this page instead' do
      get map_v2_path

      expect(page_html.at_css('input[name="gpsFilteringEnabled"]')).to be_nil
      expect(page_html.at_css('[data-testid="enabled-modes-fieldset"]')).to be_nil
      expect(page_html.css('a').map { _1['href'] }).to include(settings_data_processing_path)
    end
  end
end
