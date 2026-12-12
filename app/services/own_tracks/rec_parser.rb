# frozen_string_literal: true

class OwnTracks::RecParser
  attr_reader :file

  def initialize(file)
    @file = file
  end

  def call
    each.to_a
  end

  # Yields each parsed record instead of returning them all. Accepts a String
  # (existing callers, e.g. specs) or an IO/lazy line source, so an importer can
  # feed a large .rec file one line at a time without ever holding the whole
  # file plus every parsed record in memory at once.
  #
  # Unparseable lines and non-location records (lwt, waypoints, event) yield
  # nothing rather than nil: a .rec is a mixed log, and callers should not have
  # to guard against a nil that the old `call` filtered out with `compact`.
  def each
    return enum_for(:each) unless block_given?

    lines.each do |line|
      record = parse_line(line)
      yield record if record
    end
  end

  private

  def lines
    file.respond_to?(:each_line) ? file.each_line : file.split("\n").each
  end

  def parse_line(line)
    # Try tab-separated first, then fall back to whitespace-separated
    parts = line.split("\t")

    # If tab splitting didn't work (only 1 part), try whitespace splitting
    parts = line.split(/\s+/, 3) if parts.size == 1

    Oj.load(parts[2]) if parts.size > 2 && parts[1].strip == '*'
  rescue Oj::ParseError
    # A .rec file is a line-delimited log of independent records. Skip a
    # single unparseable (e.g. truncated) line rather than aborting the
    # whole import; valid records on either side are still returned.
    nil
  end
end
