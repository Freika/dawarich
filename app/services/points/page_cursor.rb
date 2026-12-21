# frozen_string_literal: true

# A cursor continues one ordered, filtered history. Always reapply the user's
# authorized scope. A change to that history makes the caller restart the walk.
class Points::PageCursor
  class Invalid < StandardError; end

  attr_reader :page, :purpose

  def initialize(token:, scope:, order:, size:, revision:)
    @order = order
    @scope = scope
    @size = size
    @purpose = Digest::SHA256.hexdigest([scope.to_sql, order, size, revision].to_json)
    @page = 1
    return if token == 'start'

    raise Invalid unless token.is_a?(String)

    position = verifier.verified(token, purpose: @purpose)
    raise Invalid unless position

    @time, @id, @page = position
  end

  def records
    relation = @scope.order(timestamp: @order, id: @order).limit(@size)
    return relation if page == 1

    operator = @order == 'asc' ? '>' : '<'
    relation.where("(points.timestamp, points.id) #{operator} (?, ?)", @time, @id)
  end

  def next_token(record)
    last = record.stringify_keys
    verifier.generate([last.fetch('timestamp'), last.fetch('id'), page + 1], purpose: @purpose)
  end

  private

  def verifier
    Rails.application.message_verifier('points-page-v1')
  end
end
