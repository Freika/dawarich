# frozen_string_literal: true

require 'rails_helper'

RSpec.describe User, type: :model do
  describe '#admin?' do
    it 'holds no admin rights while disabled and gets them back when re-enabled' do
      admin = create(:user, :admin)

      admin.update!(status: :inactive)
      expect(admin.reload.admin?).to be(false)

      admin.update!(status: :active)
      expect(admin.reload.admin?).to be(true)
    end
  end

  describe '#preferred_locale' do
    it 'normalizes a supported string locale' do
      user = build(:user, settings: { 'locale' => ' FR ' })

      expect(user.preferred_locale).to eq(:fr)
    end

    it 'treats malformed and unsupported locale values as unset' do
      [false, 42, { 'language' => 'fr' }, %w[fr], 'xx'].each do |locale|
        user = build(:user, settings: { 'locale' => locale })

        expect { user.preferred_locale }.not_to raise_error
        expect(user.preferred_locale).to be_nil
      end
    end

    it 'treats a malformed settings container as unset' do
      [false, []].each do |settings|
        user = build(:user, settings:)

        expect { user.preferred_locale }.not_to raise_error
        expect(user.preferred_locale).to be_nil
      end
    end
  end

  describe '#persist_locale!' do
    it 'normalizes a malformed settings container before saving the locale' do
      user = create(:user)
      user.update_column(:settings, [])

      expect { user.reload.persist_locale!(:fr) }.not_to raise_error

      expect(user.reload.settings).to eq('locale' => 'fr')
      expect(user.preferred_locale).to eq(:fr)
    end
  end

  describe '#safe_settings read/write gate alignment' do
    let(:gated_settings) do
      {
        'globe_projection' => true,
        'enabled_map_layers' => ['Tracks', 'Heatmap', 'Fog of War', 'Scratch map'],
        'maps' => { 'distance_unit' => 'km', 'hidden_tile_categories' => ['roads'],
                    'disabled_poi_groups' => ['shopping'] }
      }
    end

    def stripped?(user)
      ss = user.safe_settings
      ss.globe_projection == false || !ss.enabled_map_layers.include?('Heatmap') ||
        !ss.maps.key?('hidden_tile_categories')
    end

    context 'when cloud :lite user is not in a family' do
      let(:user) do
        create(:user, plan: :lite, status: :active, active_until: 1.year.from_now,
                      subscription_source: :paddle, skip_auto_trial: true, settings: gated_settings)
      end

      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

      it 'gates gated map settings on read, matching plan_restricted?' do
        expect(user.plan_restricted?).to be true
        expect(stripped?(user)).to be true
      end
    end

    context 'when cloud :lite user joins a paid :family and keeps their own subscription' do
      let(:owner) do
        create(:user, plan: :family, status: :active, active_until: 1.year.from_now,
                      subscription_source: :paddle, skip_auto_trial: true)
      end
      let(:family) { create(:family, creator: owner) }
      let(:invitation) { create(:family_invitation, family: family, invited_by: owner, email: member.email) }
      let(:member) do
        create(:user, plan: :lite, status: :active, active_until: 1.year.from_now,
                      subscription_source: :paddle, skip_auto_trial: true,
                      email: 'member@example.com', settings: gated_settings)
      end

      before do
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
        create(:family_membership, :owner, family: family, user: owner)
        Families::AcceptInvitation.new(invitation: invitation, user: member).call
        member.reload
      end

      it 'keeps the :lite plan column but treats the member as non-restricted on read' do
        expect(member.plan).to eq('lite')
        expect(member.plan_restricted?).to be false
        expect(stripped?(member)).to be false
      end
    end

    context 'when self-hosted, regardless of plan column' do
      let(:user) { create(:user, plan: :lite, skip_auto_trial: true, settings: gated_settings) }

      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

      it 'does not gate gated map settings on read, matching plan_restricted?' do
        expect(user.plan_restricted?).to be false
        expect(stripped?(user)).to be false
      end
    end
  end

  describe 'visit detection v3 stamp' do
    it 'marks new accounts as v3-native so confidence gating applies from day one' do
      expect(create(:user).reload.visits_redetected_at).to be_present
    end
  end

  describe 'associations' do
    it { is_expected.to have_many(:imports).dependent(:destroy) }
    it { is_expected.to have_many(:stats) }
    it { is_expected.to have_many(:points).class_name('Point').dependent(:destroy) }
    it { is_expected.to have_many(:exports).dependent(:destroy) }
    it { is_expected.to have_many(:notifications).dependent(:destroy) }
    it { is_expected.to have_many(:areas).dependent(:destroy) }
    it { is_expected.to have_many(:visits).dependent(:destroy) }
    it { is_expected.to have_many(:places).dependent(:destroy) }
    it { is_expected.to have_many(:trips).dependent(:destroy) }
    it { is_expected.to have_many(:tracks).dependent(:destroy) }
    it { is_expected.to have_many(:tags).dependent(:destroy) }
    it { is_expected.to have_many(:visited_places).through(:visits) }
  end

  describe 'enums' do
    it {
      is_expected.to define_enum_for(:status)
        .with_values(inactive: 0, active: 1, trial: 2, pending_payment: 3)
    }
    it {
      is_expected.to define_enum_for(:subscription_source)
        .with_values(none: 0, paddle: 1, apple_iap: 2, google_play: 3)
        .with_prefix(:sub_source)
    }
    it { is_expected.to define_enum_for(:plan).with_values(lite: 0, pro: 1, family: 2) }
  end

  describe 'plan enum' do
    it 'supports the family plan' do
      user = create(:user, plan: :family, skip_auto_trial: true)
      expect(user.family?).to be true
    end

    it 'has integer value 2 for family' do
      expect(User.plans['family']).to eq(2)
    end
  end

  describe '#persist_locale!' do
    it 'updates only the locale when its settings snapshot is stale' do
      stale_user = create(:user)
      User.where(id: stale_user.id).update_all(
        settings: stale_user.settings.merge('concurrent_preference' => 'preserved')
      )

      stale_user.persist_locale!(:de)

      expect(stale_user.reload.settings).to include(
        'locale' => 'de',
        'concurrent_preference' => 'preserved'
      )
    end
  end

  describe 'archival warning reset on plan change' do
    it 'clears archival warnings and stale lite_since when the plan leaves lite' do
      user = create(:user, skip_auto_trial: true)
      user.update_column(:plan, User.plans[:lite])
      user.update_column(:settings, user.settings.merge(
                                      'lite_since' => 1.day.ago.iso8601,
                                      'archival_warnings' => { '11mo' => 1.day.ago.iso8601 }
                                    ))

      user.update!(plan: :pro)

      expect(user.reload.settings).not_to have_key('lite_since')
      expect(user.settings).not_to have_key('archival_warnings')
    end

    it 'resets stale archival warnings when re-entering lite without stamping lite_since' do
      user = create(:user, skip_auto_trial: true)
      user.update_column(:plan, User.plans[:pro])
      user.update_column(:settings, user.settings.merge('archival_warnings' => { '12mo' => 1.year.ago.iso8601 }))

      user.update!(plan: :lite)

      expect(user.reload.settings).not_to have_key('archival_warnings')
      expect(user.settings).not_to have_key('lite_since')
    end

    it 'preserves other settings keys when resetting' do
      user = create(:user, skip_auto_trial: true)
      user.update_column(:plan, User.plans[:pro])
      user.update_column(:settings, user.settings.merge('maps' => { 'distance_unit' => 'km' },
                                                        'archival_warnings' => { '11mo' => 1.day.ago.iso8601 }))

      user.update!(plan: :lite)

      expect(user.reload.settings).not_to have_key('archival_warnings')
      expect(user.settings['maps']).to eq('distance_unit' => 'km')
    end

    it 'does not touch settings when the plan does not change' do
      user = create(:user, skip_auto_trial: true)
      user.update_column(:plan, User.plans[:lite])
      user.update_column(:settings, user.settings.merge('archival_warnings' => { '11mo' => 1.day.ago.iso8601 }))

      expect { user.update!(email: 'new-address@example.com') }
        .not_to(change { user.reload.settings['archival_warnings'] })
    end
  end

  describe 'product analytics consent' do
    before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

    it 'tracks nobody who has not chosen yet, and asks them' do
      user = build(:user)

      expect(user.analytics_tracked?).to be(false)
      expect(user.analytics_choice_pending?).to be(true)
    end

    it 'tracks a user who allowed it and asks no more' do
      user = build(:user, :analytics_consented)

      expect(user.analytics_tracked?).to be(true)
      expect(user.analytics_choice_pending?).to be(false)
    end

    it 'tracks nobody who declined' do
      user = build(:user, product_analytics_consent: false)

      expect(user.analytics_tracked?).to be(false)
      expect(user.analytics_choice_pending?).to be(false)
    end

    it 'neither tracks nor asks on a self-hosted instance' do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
      user = build(:user, :analytics_consented)

      expect(user.analytics_tracked?).to be(false)
      expect(build(:user).analytics_choice_pending?).to be(false)
    end
  end

  describe 'changelog consent' do
    it 'defaults to nil (not yet prompted) and reports prompt pending' do
      user = create(:user)
      expect(user.changelog_consent).to be_nil
      expect(user.changelog_prompt_pending?).to be(true)
    end

    it 'records a granted choice' do
      user = create(:user)
      user.update!(changelog_consent: :granted)
      expect(user.changelog_consent_granted?).to be(true)
      expect(user.changelog_prompt_pending?).to be(false)
    end

    it 'records a declined choice' do
      user = create(:user)
      user.update!(changelog_consent: :declined)
      expect(user.changelog_consent_declined?).to be(true)
      expect(user.changelog_prompt_pending?).to be(false)
    end
  end

  describe '#effective_plan' do
    context 'when self-hosted' do
      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

      it 'returns the raw plan regardless of family membership' do
        user = create(:user, plan: :lite, skip_auto_trial: true)

        expect(user.effective_plan).to eq(:lite)
      end
    end

    context 'when cloud' do
      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

      it 'returns :pro for a cloud pro user' do
        user = create(:user, plan: :pro, skip_auto_trial: true)

        expect(user.effective_plan).to eq(:pro)
      end

      it 'returns :family for a family owner' do
        owner = create(:user, plan: :family, skip_auto_trial: true)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)

        expect(owner.effective_plan).to eq(:family)
      end

      it 'returns :lite for a lite user not in a family' do
        user = create(:user, plan: :lite, skip_auto_trial: true)

        expect(user.effective_plan).to eq(:lite)
      end

      it 'returns :family for a lite member of a family-plan family' do
        owner = create(:user, plan: :family, skip_auto_trial: true)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)
        member = create(:user, plan: :lite, skip_auto_trial: true)
        create(:family_membership, family: family, user: member)

        expect(member.effective_plan).to eq(:family)
      end

      it 'returns the raw plan for a lite member whose family owner is not on the family plan' do
        owner = create(:user, plan: :pro, skip_auto_trial: true)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)
        member = create(:user, plan: :lite, skip_auto_trial: true)
        create(:family_membership, family: family, user: member)

        expect(member.effective_plan).to eq(:lite)
      end

      it 'reverts members to their raw plan once the owner subscription lapses' do
        owner = create(:user, plan: :family, skip_auto_trial: true, status: :inactive,
                              active_until: 1.day.ago)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)
        member = create(:user, plan: :lite, skip_auto_trial: true)
        create(:family_membership, family: family, user: member)

        expect(member.effective_plan).to eq(:lite)
        expect(member.full_access?).to be false
      end

      it 'keeps members on family access while a cancelled owner is still inside the paid period' do
        owner = create(:user, plan: :family, skip_auto_trial: true, status: :inactive,
                              active_until: 10.days.from_now)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)
        member = create(:user, plan: :lite, skip_auto_trial: true)
        create(:family_membership, family: family, user: member)

        expect(member.effective_plan).to eq(:family)
      end

      it 'grants members family access while the owner is on a trial' do
        owner = create(:user, plan: :family, skip_auto_trial: true, status: :trial,
                              active_until: 7.days.from_now)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)
        member = create(:user, plan: :lite, skip_auto_trial: true)
        create(:family_membership, family: family, user: member)

        expect(member.effective_plan).to eq(:family)
      end

      it 'reverts members when the owner has no subscription window at all' do
        owner = create(:user, plan: :family, skip_auto_trial: true, active_until: nil)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)
        member = create(:user, plan: :lite, skip_auto_trial: true)
        create(:family_membership, family: family, user: member)

        expect(member.effective_plan).to eq(:lite)
      end

      it 'reverts to the raw plan after the member leaves the family' do
        owner = create(:user, plan: :family, skip_auto_trial: true)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)
        member = create(:user, plan: :lite, skip_auto_trial: true)
        membership = create(:family_membership, family: family, user: member)

        membership.destroy!
        member.reload

        expect(member.effective_plan).to eq(:lite)
      end

      it 'reverts all members when the owner plan drops below family, leaving the family dormant' do
        owner = create(:user, plan: :family, skip_auto_trial: true)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)
        member = create(:user, plan: :lite, skip_auto_trial: true)
        create(:family_membership, family: family, user: member)

        expect(member.full_access?).to be true

        owner.update!(plan: :pro)
        member.reload

        expect(member.full_access?).to be false
        expect(member.effective_plan).to eq(:lite)
        expect(member.in_family?).to be true
        expect(Family.exists?(family.id)).to be true
        expect(family.members).to include(member, owner)
      end
    end
  end

  describe '#full_access?' do
    context 'when self-hosted' do
      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

      it 'is true even for a lite user' do
        user = create(:user, plan: :lite, skip_auto_trial: true)

        expect(user.full_access?).to be true
      end
    end

    context 'when cloud' do
      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

      it 'is true for pro' do
        expect(create(:user, plan: :pro, skip_auto_trial: true).full_access?).to be true
      end

      it 'is true for a family owner' do
        owner = create(:user, plan: :family, skip_auto_trial: true)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)

        expect(owner.full_access?).to be true
      end

      it 'is false for a lite user not in a family' do
        expect(create(:user, plan: :lite, skip_auto_trial: true).full_access?).to be false
      end

      it 'is true for a lite member of a family-plan family' do
        owner = create(:user, plan: :family, skip_auto_trial: true)
        family = create(:family, creator: owner)
        create(:family_membership, :owner, family: family, user: owner)
        member = create(:user, plan: :lite, skip_auto_trial: true)
        create(:family_membership, family: family, user: member)

        expect(member.full_access?).to be true
      end
    end
  end

  describe 'callbacks' do
    describe '#create_api_key' do
      let(:user) { create(:user) }

      it 'creates api key' do
        expect(user.api_key).to be_present
      end
    end

    describe '#activate' do
      context 'when self-hosted' do
        let!(:user) { create(:user, :inactive) }

        before do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
        end

        it 'activates user after creation' do
          expect(user.active?).to be_truthy
          expect(user.active_until).to be_within(1.minute).of(1000.years.from_now)
        end

        it 'sets plan to pro' do
          expect(user.pro?).to be true
        end
      end

      context 'when not self-hosted' do
        before do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
        end

        it 'sets user to trial instead of active' do
          user = create(:user, :inactive)

          expect(user.trial?).to be_truthy
          expect(user.active_until).to be_within(1.minute).of(7.days.from_now)
        end
      end
    end

    describe 'start_trial (invoked on create for cloud users)' do
      before do
        allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
        ActiveJob::Base.queue_adapter = :test
      end

      it 'sets trial status and active_until to 7 days from now' do
        user = create(:user, :inactive)

        expect(user.trial?).to be_truthy
        expect(user.active_until).to be_within(1.minute).of(7.days.from_now)
      end

      it 'leaves subscription_source as :none (legacy trial, no Paddle checkout yet)' do
        user = create(:user, :inactive)

        expect(user.subscription_source).to eq('none')
      end

      it 'enqueues creation webhook job' do
        expect { create(:user, :inactive) }.to have_enqueued_job(Users::CreationWebhookJob)
      end

      it 'enqueues the welcome email immediately' do
        expect { create(:user, :inactive) }
          .to have_enqueued_job(Users::MailerSendingJob).with(an_instance_of(Integer), 'welcome')
      end

      it 'enqueues the explore_features email with a 2-day delay' do
        expect { create(:user, :inactive) }
          .to have_enqueued_job(Users::MailerSendingJob).with(an_instance_of(Integer), 'explore_features')
      end

      it 'does not enqueue any billing-related emails (Manager service owns billing emails)' do
        user = create(:user, :inactive)

        %w[trial_first_payment_soon trial_converted
           pending_payment_day_1 pending_payment_day_3 pending_payment_day_7].each do |billing_type|
          expect(Users::MailerSendingJob).not_to have_been_enqueued.with(user.id, billing_type)
        end
      end
    end

    describe 'trigger_creation_webhook (cloud signups that skip trial)' do
      before { ActiveJob::Base.queue_adapter = :test }

      context 'when not self-hosted and skip_auto_trial is set' do
        before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

        it 'enqueues the creation webhook so Manager learns about the user' do
          expect { create(:user, skip_auto_trial: true) }
            .to have_enqueued_job(Users::CreationWebhookJob).with(an_instance_of(Integer))
        end

        it 'does not enqueue the trial mailer jobs' do
          user = create(:user, skip_auto_trial: true)

          expect(Users::MailerSendingJob).not_to have_been_enqueued.with(user.id, 'welcome')
          expect(Users::MailerSendingJob).not_to have_been_enqueued.with(user.id, 'explore_features')
        end

        it 'does not transition the user out of pending_payment (start_trial would)' do
          user = create(:user, status: :pending_payment, skip_auto_trial: true)

          expect(user.reload.pending_payment?).to be true
        end
      end

      context 'when self-hosted' do
        before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

        it 'does not enqueue the creation webhook (no Manager exists)' do
          expect { create(:user, skip_auto_trial: true) }
            .not_to have_enqueued_job(Users::CreationWebhookJob)
        end
      end

      context 'on update of an existing user' do
        before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

        it 'does not enqueue the creation webhook' do
          user = create(:user, skip_auto_trial: true)

          expect { user.update!(email: "renamed-#{user.email}") }
            .not_to have_enqueued_job(Users::CreationWebhookJob)
        end
      end
    end

    describe '#invalidate_plan_rate_limit_cache' do
      let!(:user) do
        u = create(:user, skip_auto_trial: true)
        u.update_columns(plan: User.plans[:lite])
        u
      end
      let(:cache_key) { "rack_attack/plan/#{user.api_key}" }

      it 'evicts the rack_attack plan cache when plan changes' do
        Rails.cache.write(cache_key, 'lite', expires_in: 2.minutes)
        expect(Rails.cache.read(cache_key)).to eq('lite')

        user.update!(plan: :pro)

        expect(Rails.cache.read(cache_key)).to be_nil
      end

      it 'does NOT evict the cache when an unrelated column changes' do
        Rails.cache.write(cache_key, 'lite', expires_in: 2.minutes)

        user.update!(active_until: 1.year.from_now)

        expect(Rails.cache.read(cache_key)).to eq('lite')
      end

      it 'evicts the cache using the previous api_key when api_key itself changes' do
        Rails.cache.write(cache_key, 'lite', expires_in: 2.minutes)

        user.update!(plan: :pro, api_key: 'rotated-key')

        expect(Rails.cache.read(cache_key)).to be_nil
      end

      it 'evicts the plan cached for the web session as well' do
        session_cache_key = "rack_attack/session_plan/#{user.id}"
        Rails.cache.write(session_cache_key, 'lite', expires_in: 2.minutes)

        user.update!(plan: :pro)

        expect(Rails.cache.read(session_cache_key)).to be_nil
      end
    end
  end

  describe 'methods' do
    let(:user) { create(:user) }

    describe '#client_cache_scope' do
      it 'is stable for a user and differs between users' do
        expect(user.client_cache_scope).to eq(user.reload.client_cache_scope)
        expect(user.client_cache_scope).not_to eq(create(:user).client_cache_scope)
      end

      it 'does not reveal the API key' do
        expect(user.client_cache_scope).not_to include(user.api_key.first(8))
      end

      it 'changes when the API key is rotated' do
        expect { user.update!(api_key: SecureRandom.hex(32)) }.to(change { user.client_cache_scope })
      end
    end

    describe '#supporter_info with the app_store_supporter flag' do
      context 'when self-hosted' do
        before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

        it 'reports an App Store supporter' do
          user.settings['app_store_supporter'] = true

          expect(user.supporter?).to be true
          expect(user.supporter_platform).to eq('app_store')
        end

        it 'accepts the flag stored as a string' do
          user.settings['app_store_supporter'] = 'true'

          expect(user.supporter?).to be true
        end

        it 'keeps the platform of an already verified supporter' do
          stub_request(:get, %r{verify\.dawarich\.app/api/v1/verify\?email_hash=})
            .to_return(status: 200, body: { supporter: true, platform: 'patreon' }.to_json,
                       headers: { 'Content-Type' => 'application/json' })
          user.settings['supporter_email'] = 'fan@example.com'
          user.settings['app_store_supporter'] = true

          expect(user.supporter_platform).to eq('patreon')
        end

        it 'falls back to the flag when the GitHub username is not a supporter' do
          stub_request(:get, %r{verify\.dawarich\.app/api/v1/verify\?github_username=})
            .to_return(status: 200, body: { supporter: false }.to_json,
                       headers: { 'Content-Type' => 'application/json' })
          user.settings['supporter_github_username'] = 'nobody'
          user.settings['app_store_supporter'] = true

          expect(user.supporter_platform).to eq('app_store')
        end

        it 'is not a supporter when the flag is false' do
          user.settings['app_store_supporter'] = false

          expect(user.supporter?).to be false
        end
      end

      context 'when on Dawarich Cloud' do
        before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

        it 'ignores the flag' do
          user.settings['app_store_supporter'] = true

          expect(user.supporter?).to be false
        end
      end
    end

    describe '#oauth_user?' do
      it 'returns true when provider is set' do
        user.update_columns(provider: 'google_oauth2', uid: '12345')
        expect(user.oauth_user?).to be true
      end

      it 'returns false when provider is nil' do
        expect(user.oauth_user?).to be false
      end
    end

    describe '#trial_state?' do
      context 'when user has trial status and no tracked points' do
        let(:user) do
          user = build(:user, :trial)
          user.save!(validate: false)
          user.update_column(:status, 'trial')
          user
        end

        it 'returns true' do
          user.points.destroy_all

          expect(user.trial_state?).to be_truthy
        end
      end

      context 'when user has trial status but has tracked points' do
        let(:user) { create(:user, :trial) }

        before do
          create(:point, user: user)
        end

        it 'returns false' do
          expect(user.trial_state?).to be_falsey
        end
      end

      context 'when user is not on trial' do
        let(:user) { create(:user, :active) }

        it 'returns false' do
          expect(user.trial_state?).to be_falsey
        end
      end
    end

    describe '#countries_visited' do
      subject { user.countries_visited }

      let!(:stat) do
        create(:stat, user:, toponyms: [
                 { 'country' => 'Germany', 'cities' => [{ 'city' => 'Berlin', 'stayed_for' => 120 }] },
                 { 'country' => 'France', 'cities' => [{ 'city' => 'Paris', 'stayed_for' => 90 }] },
                 { 'country' => 'Belgium', 'cities' => [] },
                 { 'country' => nil, 'cities' => [] },
                 { 'country' => '', 'cities' => [] }
               ])
      end

      it 'returns array of countries from stats toponyms' do
        expect(subject).to include('Germany', 'France', 'Belgium')
        expect(subject.count).to eq(3)
      end

      it 'excludes nil and empty country names' do
        expect(subject).not_to include(nil, '')
      end

      it 'includes drive-through countries with no qualifying cities' do
        expect(subject).to include('Belgium')
      end

      it 'selects only fields required for toponym aggregation' do
        queries = []
        callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] }

        ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
          user.countries_visited
        end

        row_query = queries.find { |sql| sql.include?('FROM "stats"') }
        expect(row_query).to include('"stats"."id", "stats"."toponyms"')
        expect(row_query).not_to include('"stats".*')
        expect(row_query).not_to include('h3_hex_ids')
      end
    end

    describe '#cities_visited' do
      subject { user.cities_visited }

      let!(:stat) do
        create(:stat, user:, toponyms: [
                 { 'country' => 'Germany', 'cities' => [
                   { 'city' => 'Berlin', 'stayed_for' => 120 },
                   { 'city' => nil, 'stayed_for' => 60 },
                   { 'city' => '', 'stayed_for' => 60 }
                 ] },
                 { 'country' => 'France', 'cities' => [{ 'city' => 'Paris', 'stayed_for' => 90 }] }
               ])
      end

      it 'returns array of cities from stats toponyms' do
        expect(subject).to include('Berlin', 'Paris')
        expect(subject.count).to eq(2)
      end

      it 'excludes nil and empty city names' do
        expect(subject).not_to include(nil, '')
      end

      it 'selects only fields required for toponym aggregation' do
        queries = []
        callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] }

        ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
          user.cities_visited
        end

        row_query = queries.find { |sql| sql.include?('FROM "stats"') }
        expect(row_query).to include('"stats"."id", "stats"."toponyms"')
        expect(row_query).not_to include('"stats".*')
        expect(row_query).not_to include('h3_hex_ids')
      end
    end

    describe '#total_countries' do
      subject { user.total_countries }

      let!(:stat) do
        create(:stat, user:, toponyms: [
                 { 'country' => 'Germany', 'cities' => [{ 'city' => 'Berlin', 'stayed_for' => 120 }] },
                 { 'country' => 'France', 'cities' => [{ 'city' => 'Paris', 'stayed_for' => 90 }] },
                 { 'country' => 'Belgium', 'cities' => [] },
                 { 'country' => nil, 'cities' => [] }
               ])
      end

      it 'returns number of countries in stats toponyms' do
        expect(subject).to eq(3)
      end

      it 'includes drive-through countries with empty cities' do
        expect(user.countries_visited).to include('Belgium')
      end
    end

    describe '#total_cities' do
      subject { user.total_cities }

      let!(:stat) do
        create(:stat, user:, toponyms: [
                 { 'country' => 'Germany', 'cities' => [
                   { 'city' => 'Berlin', 'stayed_for' => 120 },
                   { 'city' => 'Paris', 'stayed_for' => 90 },
                   { 'city' => nil, 'stayed_for' => 60 }
                 ] }
               ])
      end

      it 'returns number of cities from stats toponyms' do
        expect(subject).to eq(2)
      end
    end

    describe '#total_reverse_geocoded_points' do
      subject { user.total_reverse_geocoded_points }

      let!(:reverse_geocoded_point) { create(:point, :reverse_geocoded, user:) }
      let!(:not_reverse_geocoded_point) { create(:point, user:, reverse_geocoded_at: nil) }

      it 'returns number of reverse geocoded points' do
        expect(subject).to eq(1)
      end
    end

    describe '#years_tracked' do
      let!(:points) do
        [
          DateTime.new(2024, 1, 1, 5, 0, 0),
          DateTime.new(2024, 3, 1, 5, 0, 0),
          DateTime.new(2023, 12, 1, 5, 0, 0)
        ].flat_map do |month|
          (1..3).map { |i| create(:point, user:, timestamp: month + i.minutes) }
        end
      end

      it 'returns only tracked months in calendar order for each year' do
        expect(user.years_tracked).to eq([
                                           { year: 2024, months: %w[Jan Mar] },
                                           { year: 2023, months: ['Dec'] }
                                         ])
      end

      context 'when the user has no points' do
        let(:user_without_points) { create(:user) }

        it 'returns an empty array' do
          expect(user_without_points.years_tracked).to eq([])
        end
      end

      context 'when years_tracked was cached before points arrived' do
        let(:user_without_points) { create(:user) }
        let(:december_2026) { Time.utc(2026, 12, 1, 12).to_i }

        it 'includes years from points created after an empty list was cached' do
          expect(user_without_points.years_tracked).to eq([])

          Points::Intake.call(
            user_id: user_without_points.id,
            payloads: [{ lonlat: 'POINT(8.5417 47.3769)', timestamp: december_2026 }]
          )

          expect(user_without_points.years_tracked).to eq([{ year: 2026, months: ['Dec'] }])
        end

        it 'includes a newly imported year that was missing from the cached list' do
          create(:point, user: user_without_points, timestamp: Time.utc(2024, 5, 1, 12).to_i)
          expect(user_without_points.years_tracked).to eq([{ year: 2024, months: ['May'] }])

          Points::Intake.call(
            user_id: user_without_points.id,
            mode: :bulk,
            payloads: [{ lonlat: 'POINT(8.5417 47.3769)', timestamp: Time.utc(2023, 11, 2, 9).to_i }]
          )

          expect(user_without_points.years_tracked).to eq(
            [
              { year: 2024, months: ['May'] },
              { year: 2023, months: ['Nov'] }
            ]
          )
        end

        it 'drops a year after its last points are deleted' do
          point = create(:point, user: user_without_points, timestamp: december_2026)
          expect(user_without_points.years_tracked).to eq([{ year: 2026, months: ['Dec'] }])

          Points::Destroyer.new(user_without_points, point.id).call

          expect(user_without_points.years_tracked).to eq([])
        end
      end
    end

    describe '#can_subscribe?' do
      context 'when Dawarich is self-hosted' do
        before do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
        end

        context 'when user is active' do
          let!(:user) { create(:user, status: :active, active_until: 1000.years.from_now) }

          it 'returns false' do
            expect(user.can_subscribe?).to be_falsey
          end
        end

        context 'when user is inactive' do
          let(:user) { create(:user, :inactive) }

          it 'returns false' do
            expect(user.can_subscribe?).to be_falsey
          end
        end
      end

      context 'when Dawarich is not self-hosted' do
        before do
          allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
        end

        context 'when user is active' do
          let(:user) { create(:user, status: :active, active_until: 1000.years.from_now) }

          it 'returns false' do
            user.update(status: :active)

            expect(user.can_subscribe?).to be_falsey
          end
        end

        context 'when user is inactive' do
          let(:user) do
            user = build(:user, :inactive)
            user.save!(validate: false)
            user.update_columns(status: 'inactive', active_until: 1.day.ago)
            user
          end

          it 'returns true' do
            expect(user.can_subscribe?).to be_truthy
          end
        end

        context 'when user is on trial' do
          let(:user) { create(:user, :trial, active_until: 1.week.from_now) }

          it 'returns true' do
            expect(user.can_subscribe?).to be_truthy
          end
        end
      end
    end

    describe '#auto_converting_trial?' do
      # skip_auto_trial suppresses the after_commit `activate` (self-hosted)
      # and `start_trial` (cloud) hooks so the factory trait's values
      # (`status`, `active_until`) survive to the assertion instead of
      # being overwritten on commit.
      it 'is true for a Paddle reverse-trial user with a future active_until' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now, subscription_source: :paddle)
        expect(user.auto_converting_trial?).to be true
      end

      it 'is true for an Apple IAP trial user' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now,
subscription_source: :apple_iap)
        expect(user.auto_converting_trial?).to be true
      end

      it 'is true for a Google Play trial user' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now,
subscription_source: :google_play)
        expect(user.auto_converting_trial?).to be true
      end

      it 'is false for a legacy trial user with no subscription source' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now, subscription_source: :none)
        expect(user.auto_converting_trial?).to be false
      end

      it 'is false when the trial has expired (active_until in the past)' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.day.ago, subscription_source: :paddle)
        expect(user.auto_converting_trial?).to be false
      end

      it 'is false for an active (post-trial) user' do
        user = create(:user, :active, skip_auto_trial: true, active_until: 1.year.from_now,
subscription_source: :paddle)
        expect(user.auto_converting_trial?).to be false
      end

      it 'is false for a pending_payment user (no trial started yet)' do
        user = create(:user, skip_auto_trial: true, status: :pending_payment, active_until: nil,
subscription_source: :none)
        expect(user.auto_converting_trial?).to be false
      end
    end

    describe '#legacy_trial?' do
      # Mirrors #auto_converting_trial?: same trial? root, opposite branch on
      # sub_source_none?. Together they partition all trial? users into
      # "no payment method on file" (legacy) vs "card attached" (auto-converting).
      it 'is true for a trial user with no subscription source' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now, subscription_source: :none)
        expect(user.legacy_trial?).to be true
      end

      it 'is true for an expired trial user with no subscription source' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.day.ago, subscription_source: :none)
        expect(user.legacy_trial?).to be true
      end

      it 'is false for a Paddle reverse-trial user (card on file)' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now, subscription_source: :paddle)
        expect(user.legacy_trial?).to be false
      end

      it 'is false for an Apple IAP trial user' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now,
subscription_source: :apple_iap)
        expect(user.legacy_trial?).to be false
      end

      it 'is false for a Google Play trial user' do
        user = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now,
subscription_source: :google_play)
        expect(user.legacy_trial?).to be false
      end

      it 'is false for an active user' do
        user = create(:user, :active, skip_auto_trial: true, active_until: 1.year.from_now, subscription_source: :none)
        expect(user.legacy_trial?).to be false
      end

      it 'is false for a pending_payment user' do
        user = create(:user, skip_auto_trial: true, status: :pending_payment, active_until: nil,
subscription_source: :none)
        expect(user.legacy_trial?).to be false
      end

      it 'is mutually exclusive with #auto_converting_trial? for any trial user' do
        legacy = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now,
subscription_source: :none)
        auto = create(:user, :trial, skip_auto_trial: true, active_until: 1.week.from_now, subscription_source: :paddle)

        expect(legacy.legacy_trial? && legacy.auto_converting_trial?).to be false
        expect(auto.legacy_trial? && auto.auto_converting_trial?).to be false
        expect(legacy.legacy_trial? || legacy.auto_converting_trial?).to be true
        expect(auto.legacy_trial? || auto.auto_converting_trial?).to be true
      end
    end

    describe '#export_data' do
      it 'enqueues the export data job' do
        expect { user.export_data }.to have_enqueued_job(Users::ExportDataJob).with(user.id)
      end
    end

    describe '#timezone' do
      context 'when timezone is not set in settings' do
        it 'returns UTC as default' do
          expect(user.timezone).to eq('UTC')
        end
      end

      context 'when timezone is set in settings' do
        let(:user) { create(:user, settings: { 'timezone' => 'Europe/Berlin' }) }

        it 'returns the user timezone from settings' do
          expect(user.timezone).to eq('Europe/Berlin')
        end
      end

      context 'when timezone is set to America/New_York' do
        let(:user) { create(:user, settings: { 'timezone' => 'America/New_York' }) }

        it 'returns the configured timezone' do
          expect(user.timezone).to eq('America/New_York')
        end
      end
    end
  end

  describe '.from_omniauth' do
    let(:auth_hash) do
      OmniAuth::AuthHash.new(
        {
          provider: 'github',
          uid: '123545',
          info: {
            email: email,
            name: 'Test User'
          }
        }
      )
    end

    context 'when a local-password user exists with the same email' do
      let(:email) { 'existing@example.com' }
      let!(:existing_user) { create(:user, email: email, provider: nil, uid: nil) }

      it 'raises LinkVerificationSent rather than auto-linking' do
        expect { described_class.from_omniauth(auth_hash) }
          .to raise_error(Auth::FindOrCreateOauthUser::LinkVerificationSent)
      end

      it 'leaves the existing user unmodified' do
        described_class.from_omniauth(auth_hash)
      rescue Auth::FindOrCreateOauthUser::LinkVerificationSent
        existing_user.reload
        expect(existing_user.provider).to be_nil
        expect(existing_user.uid).to be_nil
      end

      it 'does not create a new user' do
        expect do
          described_class.from_omniauth(auth_hash)
        rescue Auth::FindOrCreateOauthUser::LinkVerificationSent
          nil
        end.not_to change(User, :count)
      end
    end

    context 'when an OAuth user already exists with this provider+uid' do
      let(:email) { 'linked@example.com' }
      let!(:existing_user) { create(:user, email: email, provider: 'github', uid: '123545') }

      it 'returns the linked user without creating a new one' do
        user = described_class.from_omniauth(auth_hash)
        expect(user).to eq(existing_user)
      end
    end

    context 'when user does not exist' do
      let(:email) { 'new@example.com' }

      it 'creates a new user with the OAuth email' do
        expect do
          described_class.from_omniauth(auth_hash)
        end.to change(User, :count).by(1)

        user = User.last
        expect(user.email).to eq(email)
      end

      it 'generates a random password for the new user' do
        user = described_class.from_omniauth(auth_hash)
        expect(user.encrypted_password).to be_present
      end

      it 'returns a persisted user' do
        user = described_class.from_omniauth(auth_hash)
        expect(user.persisted?).to be true
      end
    end

    context 'when OAuth provider is Google' do
      let(:email) { 'google@example.com' }
      let(:auth_hash) do
        OmniAuth::AuthHash.new(
          {
            provider: 'google_oauth2',
            uid: '123545',
            info: {
              email: email,
              name: 'Google User'
            },
            extra: {
              raw_info: { email_verified: true }
            }
          }
        )
      end

      it 'creates a user from Google OAuth data' do
        user = described_class.from_omniauth(auth_hash)
        expect(user.email).to eq(email)
        expect(user.persisted?).to be true
      end

      context 'when the same Google account was first registered via the mobile app' do
        let!(:mobile_user) do
          create(:user,
                 email: email,
                 provider: Api::V1::Auth::GoogleController::PROVIDER,
                 uid: '123545')
        end

        it 'signs in the existing user by identity without prompting to link' do
          user = nil
          expect do
            user = described_class.from_omniauth(auth_hash)
          end.not_to change(User, :count)

          expect(user).to eq(mobile_user)
        end
      end
    end

    context 'when email is blank or nil' do
      let(:email) { nil }

      it 'creates a user with a placeholder email so the account is reachable by uid' do
        user = described_class.from_omniauth(auth_hash)
        expect(user.persisted?).to be true
        expect(user.email).to include('@github.dawarich.app')
      end
    end
  end

  describe 'skip_auto_trial' do
    context 'on cloud (not self-hosted)' do
      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(false) }

      it 'starts the trial by default (7-day trial window)' do
        user = create(:user, :inactive)
        expect(user.trial?).to be true
        expect(user.active_until).to be_within(1.minute).of(7.days.from_now)
      end

      it 'does not start the trial when skip_auto_trial is true' do
        user = create(:user, skip_auto_trial: true, status: :inactive, active_until: nil)
        expect(user.status).to eq('inactive')
        expect(user.active_until).to be_nil
      end
    end

    context 'on self-hosted' do
      before { allow(DawarichSettings).to receive(:self_hosted?).and_return(true) }

      it 'auto-activates by default' do
        user = create(:user, :inactive)
        expect(user.active?).to be true
      end

      it 'does not auto-activate when skip_auto_trial is true' do
        user = create(:user, skip_auto_trial: true, status: :inactive, active_until: nil)
        expect(user.status).to eq('inactive')
        expect(user.active_until).to be_nil
      end
    end
  end

  describe '#generate_subscription_token' do
    let(:user) { create(:user) }
    let(:secret) { ENV.fetch('JWT_SECRET_KEY', 'test_secret') }

    def decode(token)
      JWT.decode(token, secret, true, { algorithm: 'HS256' }).first
    end

    it 'encodes user_id, email, and exp by default (no theme claim)' do
      payload = decode(user.generate_subscription_token)

      expect(payload['user_id']).to eq(user.id)
      expect(payload['email']).to eq(user.email)
      expect(payload).not_to have_key('theme')
      expect(payload['exp']).to be > Time.current.to_i
      expect(payload).not_to have_key('plan')
      expect(payload).not_to have_key('interval')
    end

    it 'includes plan and interval when provided' do
      payload = decode(user.generate_subscription_token(plan: 'pro', interval: 'annual'))

      expect(payload['plan']).to eq('pro')
      expect(payload['interval']).to eq('annual')
    end

    it 'omits plan/interval when blank' do
      payload = decode(user.generate_subscription_token(plan: '', interval: nil))

      expect(payload).not_to have_key('plan')
      expect(payload).not_to have_key('interval')
    end

    it "includes purpose: 'checkout' as a defense-in-depth audience claim" do
      payload = decode(user.generate_subscription_token)

      expect(payload['purpose']).to eq('checkout')
    end

    it 'includes a unique jti on every token' do
      payload_a = decode(user.generate_subscription_token)
      payload_b = decode(user.generate_subscription_token)

      expect(payload_a['jti']).to be_a(String)
      expect(payload_a['jti']).to be_present
      expect(payload_b['jti']).to be_a(String)
      expect(payload_a['jti']).not_to eq(payload_b['jti'])
    end

    it 'raises KeyError when JWT_SECRET_KEY is unset (fail-loud on misconfiguration)' do
      env_without_jwt = ENV.to_h.tap { |h| h.delete('JWT_SECRET_KEY') }
      stub_const('ENV', env_without_jwt)

      expect { user.generate_subscription_token }.to raise_error(KeyError)
    end
  end

  describe 'subscription columns' do
    it 'has a subscription_source column defaulting to 0' do
      user = create(:user)
      expect(user.read_attribute_before_type_cast(:subscription_source)).to eq(0)
    end

    it 'has a nullable signup_variant column' do
      user = create(:user)
      expect(user.signup_variant).to be_nil
    end

    it 'does not index subscription_source (no query path filters by it)' do
      indexes = ActiveRecord::Base.connection.indexes(:users).map(&:columns)
      expect(indexes).not_to include(['subscription_source'])
    end
  end

  describe 'status enum' do
    it 'includes pending_payment with value 3' do
      expect(User.statuses['pending_payment']).to eq(3)
    end

    it 'exposes predicate pending_payment?' do
      user = create(:user)
      user.update!(status: :pending_payment)
      expect(user.pending_payment?).to be true
    end
  end

  describe 'subscription_source enum' do
    it 'defaults to :none for new users' do
      user = create(:user)
      expect(user.subscription_source).to eq('none')
    end

    it 'accepts paddle, apple_iap, google_play' do
      user = create(:user)
      %i[paddle apple_iap google_play].each do |source|
        user.update!(subscription_source: source)
        expect(user.subscription_source).to eq(source.to_s)
      end
    end

    it 'exposes prefixed predicates (sub_source_paddle? etc.)' do
      user = create(:user, subscription_source: :paddle)
      expect(user.sub_source_paddle?).to be true
      expect(user.sub_source_none?).to be false
    end
  end

  describe 'email campaign scheduling on trial start' do
    include ActiveJob::TestHelper

    before do
      allow(DawarichSettings).to receive(:self_hosted?).and_return(false)
      ActiveJob::Base.queue_adapter = :test
    end

    after { clear_enqueued_jobs }

    it 'enqueues welcome and explore_features (product emails only; billing is owned by Manager)' do
      user = build(:user)
      user.save!

      expect(Users::MailerSendingJob).to have_been_enqueued.with(user.id, 'welcome')
      expect(Users::MailerSendingJob).to have_been_enqueued.with(user.id, 'explore_features')
    end

    it 'enqueues the creation webhook job so Manager can sync billing state' do
      user = build(:user)

      expect { user.save! }.to have_enqueued_job(Users::CreationWebhookJob).with(an_instance_of(Integer))
    end

    it 'does not enqueue any billing-related mailer jobs from start_trial' do
      user = build(:user)
      user.save!

      %w[trial_first_payment_soon trial_converted
         pending_payment_day_1 pending_payment_day_3 pending_payment_day_7].each do |billing_type|
        expect(Users::MailerSendingJob).not_to have_been_enqueued.with(user.id, billing_type)
      end
    end
  end

  describe 'OTP lockout' do
    let(:user) { create(:user) }

    describe '#otp_locked?' do
      it 'returns false when otp_locked_at is nil' do
        expect(user.otp_locked?).to be false
      end

      it 'returns true when locked within the lock duration' do
        user.update_columns(otp_locked_at: 1.minute.ago)
        expect(user.otp_locked?).to be true
      end

      it 'returns false when lock has expired' do
        user.update_columns(otp_locked_at: 31.minutes.ago)
        expect(user.otp_locked?).to be false
      end
    end

    describe '#register_failed_otp_attempt!' do
      before  { Rails.cache.delete("otp_lockout_email_throttle/user/#{user.id}") }
      after   { Rails.cache.delete("otp_lockout_email_throttle/user/#{user.id}") }

      it 'increments failed_otp_attempts' do
        expect { user.register_failed_otp_attempt! }
          .to change { user.reload.failed_otp_attempts }.from(0).to(1)
      end

      it 'does not lock the account below the threshold' do
        (User::MAX_FAILED_OTP_ATTEMPTS - 1).times { user.register_failed_otp_attempt! }
        expect(user.reload.otp_locked_at).to be_nil
      end

      it 'locks the account when threshold is reached' do
        User::MAX_FAILED_OTP_ATTEMPTS.times { user.register_failed_otp_attempt! }
        expect(user.reload.otp_locked_at).to be_present
      end

      it 'enqueues a lockout email when threshold is reached' do
        (User::MAX_FAILED_OTP_ATTEMPTS - 1).times { user.register_failed_otp_attempt! }
        expect { user.register_failed_otp_attempt! }
          .to have_enqueued_mail(UsersMailer, :otp_account_locked)
      end

      it 'does not enqueue a lockout email below the threshold' do
        expect { user.register_failed_otp_attempt! }
          .not_to have_enqueued_mail(UsersMailer, :otp_account_locked)
      end

      it 'is a no-op while the account is already locked' do
        User::MAX_FAILED_OTP_ATTEMPTS.times { user.register_failed_otp_attempt! }
        locked_at = user.reload.otp_locked_at
        count = user.failed_otp_attempts

        expect { user.register_failed_otp_attempt! }
          .not_to have_enqueued_mail(UsersMailer, :otp_account_locked)
        user.reload
        expect(user.otp_locked_at).to eq(locked_at)
        expect(user.failed_otp_attempts).to eq(count)
      end

      it 'resets the counter and starts fresh after the lock has expired' do
        user.update_columns(failed_otp_attempts: User::MAX_FAILED_OTP_ATTEMPTS, otp_locked_at: 31.minutes.ago)

        expect { user.register_failed_otp_attempt! }
          .not_to have_enqueued_mail(UsersMailer, :otp_account_locked)
        user.reload
        expect(user.otp_locked_at).to be_nil
        expect(user.failed_otp_attempts).to eq(1)
      end
    end

    describe '#reset_failed_otp_attempts!' do
      it 'clears failed_otp_attempts and otp_locked_at' do
        user.update_columns(failed_otp_attempts: 5, otp_locked_at: 1.minute.ago)
        user.reset_failed_otp_attempts!
        user.reload
        expect(user.failed_otp_attempts).to eq(0)
        expect(user.otp_locked_at).to be_nil
      end

      it 'is a no-op when already at defaults' do
        user.reset_failed_otp_attempts!
        user.reload
        expect(user.failed_otp_attempts).to eq(0)
        expect(user.otp_locked_at).to be_nil
      end
    end

    describe '#reset_password' do
      it 'clears the OTP lockout when the password is successfully reset' do
        user.update_columns(failed_otp_attempts: User::MAX_FAILED_OTP_ATTEMPTS, otp_locked_at: 1.minute.ago)

        user.reset_password('newpassword12345', 'newpassword12345')
        user.reload

        expect(user.failed_otp_attempts).to eq(0)
        expect(user.otp_locked_at).to be_nil
      end

      it 'does not clear the OTP lockout when the password reset fails validation' do
        user.update_columns(failed_otp_attempts: User::MAX_FAILED_OTP_ATTEMPTS, otp_locked_at: 1.minute.ago)

        user.reset_password('short', 'short')
        user.reload

        expect(user.failed_otp_attempts).to eq(User::MAX_FAILED_OTP_ATTEMPTS)
        expect(user.otp_locked_at).to be_present
      end
    end
  end

  describe 'name columns' do
    it 'persists first_name and last_name' do
      user = create(:user, first_name: 'Ada', last_name: 'Lovelace')
      expect(user.reload.first_name).to eq('Ada')
      expect(user.reload.last_name).to eq('Lovelace')
    end
  end

  describe '#gps_noise_recheck_pending?' do
    let(:job) { DataMigrations::RecalculateAnomaliesUserJob }
    let(:user) { create(:user) }

    def stamp(**pairs)
      user.update!(settings: user.settings.merge(pairs.transform_keys(&:to_s)))
    end

    it 'is pending once the dispatcher has handed the account to a rebuild' do
      stamp(job::QUEUED_SETTINGS_KEY => Time.current.iso8601)

      expect(user.gps_noise_recheck_pending?).to be true
    end

    it 'is not pending once the rebuild has stamped the account' do
      stamp(
        job::QUEUED_SETTINGS_KEY => Time.current.iso8601,
        job::RECALCULATED_SETTINGS_KEY => Time.current.iso8601
      )

      expect(user.gps_noise_recheck_pending?).to be false
    end

    it 'is not pending for an account the dispatcher never handed out' do
      create(:point, user: user)

      expect(user.gps_noise_recheck_pending?).to be false
    end

    it 'is not pending for an account the dispatcher settled without running it' do
      now = Time.current.iso8601
      stamp(job::QUEUED_SETTINGS_KEY => now, job::RECALCULATED_SETTINGS_KEY => now)

      expect(user.gps_noise_recheck_pending?).to be false
    end
  end
end
