# frozen_string_literal: true

class Users::DigestsMailer < ApplicationMailer
  helper Users::DigestsHelper
  helper CountryFlagHelper
  helper Users::DigestsMailerHelper
  helper WeekStartHelper
  helper Users::WrappedEmailHelper

  SIGNIFICANT_MINUTES = 60
  TOP_LIMIT = 5

  def year_end_digest
    @user = params[:user]
    @digest = params[:digest]
    @distance_unit = distance_unit
    prepare_passport if @digest.wrapped_eligible?
    @top_countries = significant_locations(@digest.top_countries_by_time).first(TOP_LIMIT)
    @top_cities = significant_locations(@digest.top_cities_by_time).first(TOP_LIMIT)
    @transport_modes = transport_modes
    @upgrade_url = wrapped_upgrade_url

    mail(
      to: @user.email,
      subject: I18n.t('mailers.users.digests.year_end.subject', year: @digest.year)
    )
  end

  def monthly_digest
    @user = params[:user]
    @digest = params[:digest]
    @distance_unit = distance_unit

    @daily_distances = converted_monthly_distances
    @weekday_totals = weekday_totals(@daily_distances, @digest.year, @digest.month)
    @active_days = @daily_distances.values.count { |d| d.to_f.positive? }
    @top_countries = significant_locations(@digest.time_spent_by_location.to_h['countries'])
    @top_cities = significant_locations(@digest.time_spent_by_location.to_h['cities'])
    @first_countries = @digest.first_time_visits.to_h['countries'].to_a
    @first_cities = @digest.first_time_visits.to_h['cities'].to_a

    mail(
      to: @user.email,
      subject: I18n.t(
        'mailers.users.digests.monthly.subject',
        month: I18n.l(Date.new(@digest.year, @digest.month), format: :month_name),
        year: @digest.year
      )
    )
  end

  def wrapped_ready
    @user = params[:user]
    @digest = params[:digest]
    return unless @digest.wrapped_eligible?

    @distance_unit = distance_unit
    prepare_passport

    mail(to: @user.email, subject: I18n.t('wrapped.nudge.subject', year: @digest.year))
  end

  private

  def prepare_passport
    @wrapped_url = users_digest_wrapped_url(@digest.year)
    scenes = Users::Digests::Wrapped::Scenes.new(@digest, distance_unit: @distance_unit)
    @wrapped_summary = scenes.summary_detail(@digest.wrapped_visibility)
    @card_attached = attach_wrapped_card
  end

  def attach_wrapped_card
    card = Users::Digests::Wrapped::Card.new(
      @digest,
      format: :email,
      distance_unit: @distance_unit
    )
    attachments.inline['wrapped.png'] = card.call
    true
  rescue StandardError => e
    Rails.logger.warn "Users::DigestsMailer##{action_name}: card render failed: #{e.class}"
    ExceptionReporter.call(e, "Wrapped card render failed for the #{action_name} email")
    false
  end

  def distance_unit
    @user.safe_settings.distance_unit || 'km'
  end

  def wrapped_upgrade_url
    return if DawarichSettings.self_hosted? || @user.full_access?

    trial_upgrade_url(
      plan: 'pro', utm_source: 'email', utm_medium: 'email', utm_campaign: 'wrapped_2026', utm_content: 'upgrade'
    )
  end

  def transport_modes
    @digest.transport_shares.map { |mode, percentage| [Users::Digest.transport_mode_name(mode), percentage] }
  end

  def converted_monthly_distances
    @digest.monthly_distances.to_h.transform_keys(&:to_s).transform_values do |v|
      Users::Digest.convert_distance(v, @distance_unit)
    end
  end

  def weekday_totals(daily_distances, year, month)
    totals = Array.new(7, 0.0)
    daily_distances.each do |day_str, distance|
      wday = Date.new(year, month, day_str.to_i).wday
      totals[wday] += distance.to_f
    rescue ArgumentError
      next
    end
    (totals[1..6] + [totals[0]]).map(&:round)
  end

  def significant_locations(entries)
    entries.to_a.select { |entry| entry['minutes'].to_i > SIGNIFICANT_MINUTES }
  end
end
