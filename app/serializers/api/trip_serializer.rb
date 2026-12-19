# frozen_string_literal: true

class Api::TripSerializer
  def initialize(trip)
    @trip = trip
  end

  def call
    {
      id: trip.id,
      name: trip.name,
      description: trip.description.body&.to_plain_text,
      description_html: description_html,
      started_at: trip.started_at,
      ended_at: trip.ended_at,
      distance_meters: trip.distance,
      visited_countries: trip.canonical_visited_countries,
      created_at: trip.created_at,
      updated_at: trip.updated_at
    }
  end

  private

  attr_reader :trip

  # The same sanitizer the trip page applies when it renders the description.
  def description_html
    body = trip.description.body
    ApplicationController.helpers.sanitize_action_text_content(body) if body
  end
end
