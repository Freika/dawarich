# frozen_string_literal: true

class DirectUploads::Quota
  MAX_FILE_BYTES = Integer(ENV.fetch('DIRECT_UPLOAD_MAX_BYTES', 2.gigabytes))
  MAX_DAILY_BYTES = 2 * MAX_FILE_BYTES
  MAX_DAILY_FILES = 1000

  # A batch starts several uploads in parallel. Reserve both budgets together
  # before issuing each URL, even if the client never submits its form.
  RESERVE = <<~LUA
    local files = tonumber(redis.call('HGET', KEYS[1], 'files') or 0)
    local bytes = tonumber(redis.call('HGET', KEYS[1], 'bytes') or 0)
    if files >= tonumber(ARGV[1]) or bytes + tonumber(ARGV[2]) > tonumber(ARGV[3]) then
      return 0
    end
    redis.call('HINCRBY', KEYS[1], 'files', 1)
    redis.call('HINCRBY', KEYS[1], 'bytes', ARGV[2])
    if files == 0 then redis.call('EXPIRE', KEYS[1], ARGV[4]) end
    return 1
  LUA

  def self.reserve(user_id, bytes)
    Sidekiq.redis do |redis|
      redis.call('EVAL', RESERVE, 1, "direct-uploads:#{user_id}",
                 MAX_DAILY_FILES, bytes, MAX_DAILY_BYTES, 1.day.to_i) == 1
    end
  end
end
