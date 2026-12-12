# frozen_string_literal: true

require 'nokogiri'

class Gpx::TrackImporter
  class TrkptStreamHandler < Nokogiri::XML::SAX::Document
    # libxml2 stops parsing at any well-formedness error, so a document whose
    # root element never closed lost data and is unusable whatever the message
    # says. Once the root did close, only these messages still mean the
    # document was unusable; anything else (e.g. an undeclared namespace
    # prefix on an extension element) was recovered from.
    FATAL_ERROR_PATTERNS = [
      /Premature end of data/i,
      /Extra content at the end/i,
      /Start tag expected/i
    ].freeze

    attr_reader :waypoint_count, :trackpoint_count, :route_point_count, :errors

    def initialize(import_id, import_name, &block)
      super()
      @import_id = import_id
      @import_name = import_name
      @callback = block
      @waypoint_count = 0
      @trackpoint_count = 0
      @route_point_count = 0
      @stack = nil
      @text = +''
      @trk_index = -1
      @seg_index = -1
      @trk_identity = nil
      @trk_identity_source = nil
      @capturing_trk_field = nil
      @capture_depth = 0
      @errors = []
      @depth = 0
      @root_closed = false
    end

    def start_element_namespace(name, attrs = [], _prefix = nil, _uri = nil, _namespaces = [])
      @depth += 1

      case name
      when 'trk'
        @trk_index += 1
        @seg_index = -1
        @trk_identity = nil
        @trk_identity_source = nil
        @capturing_trk_field = nil
        @capture_depth = 0
        return
      when 'trkseg'
        @seg_index += 1
        return
      when 'wpt'
        @waypoint_count += 1
        return
      when 'rtept'
        @route_point_count += 1
        return
      end

      if @capturing_trk_field
        @capture_depth += 1
        return
      end

      if @stack.nil? && !@trk_index.negative? && @seg_index.negative? && %w[src name].include?(name)
        @capturing_trk_field = name
        @capture_depth = 0
        @text = +''
        return
      end

      attrs_h = attrs.each_with_object({}) { |a, h| h[a.localname] = a.value }
      if name == 'trkpt' && @stack.nil?
        @trackpoint_count += 1
        @stack = [attrs_h]
        @text = +''
      elsif @stack
        @stack.last[name] = attrs_h
        @stack.push(attrs_h)
        @text = +''
      end
    end

    def characters(string)
      return if @capturing_trk_field && @capture_depth.positive?

      @text << string if @stack || @capturing_trk_field
    end

    def error(message)
      # Nokogiri's SAX `error` callback fires for both fatal well-formedness
      # breaks and recoverable libxml2 errors (e.g. an undeclared namespace
      # prefix on an extension element), without surfacing the severity.
      # Collect every message and decide whether the document is unusable
      # after parsing completes -- raising here would abort an otherwise
      # valid import and discard every parsed <trkpt>.
      @errors << message
    end

    def raise_if_fatal_error!
      return if @errors.empty?

      fatal =
        if @root_closed
          @errors.find { |message| FATAL_ERROR_PATTERNS.any? { |pattern| pattern.match?(message) } }
        else
          @errors.last
        end
      return unless fatal

      raise Nokogiri::XML::SyntaxError, I18n.t('services.gpx.track_importer.parse_error', message: fatal)
    end

    def end_element_namespace(name, _prefix = nil, _uri = nil)
      @depth -= 1
      @root_closed = true if @depth.zero?

      if @capturing_trk_field
        if @capture_depth.positive?
          @capture_depth -= 1
          return
        end

        if name == @capturing_trk_field
          assign_trk_identity(@text.strip, @capturing_trk_field)
          @capturing_trk_field = nil
          @text = +''
          return
        end
      end

      return if %w[trk trkseg].include?(name)
      return unless @stack

      closed = @stack.pop
      if @stack.empty?
        @callback.call(closed, tracker_id)
        @stack = nil
      else
        @stack.last[name] = @text.strip if closed.empty?
        @text = +''
      end
    end

    private

    def assign_trk_identity(value, source)
      return if value.blank?
      return if source == 'name' && @trk_identity_source == 'src'

      @trk_identity = value
      @trk_identity_source = source
    end

    def tracker_id
      return "import-#{@import_id}-orphan" if @trk_index.negative?

      trk_key = stable_trk_key || "import-#{@import_id}-trk-#{@trk_index}"
      "#{trk_key}-seg-#{[@seg_index, 0].max}"
    end

    def stable_trk_key
      return nil if @trk_identity.blank?

      identity = @trk_identity_source == 'src' ? @trk_identity : "#{@trk_identity}|import:#{@import_name}"
      "gpx-#{Digest::SHA1.hexdigest(identity)[0, 16]}-trk-#{@trk_index}"
    end
  end
end
