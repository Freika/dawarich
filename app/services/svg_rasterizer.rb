# frozen_string_literal: true

require 'open3'
require 'timeout'

module SvgRasterizer
  CONVERTER = 'rsvg-convert'
  RENDER_TIMEOUT = 10
  # Pango on macOS defaults to CoreText and ignores FONTCONFIG_FILE; Linux only has fontconfig.
  FONT_ENV = {
    'FONTCONFIG_FILE' => Rails.root.join('config/fontconfig/fonts.conf').to_s,
    'PANGOCAIRO_BACKEND' => 'fc'
  }.freeze
  CLOSED_STREAM_ERRORS = [IOError, Errno::EPIPE].freeze

  def self.call(svg, width:, height:)
    command = [CONVERTER, '-f', 'png', '-w', width.to_s, '-h', height.to_s]
    Open3.popen3(FONT_ENV, *command, pgroup: true) do |stdin, stdout, stderr, wait_thr|
      writer = quiet_thread do
        stdin.write(svg)
        stdin.close
      rescue *CLOSED_STREAM_ERRORS
        nil
      end
      output_reader = quiet_thread { stdout.read }
      error_reader = quiet_thread { stderr.read }

      begin
        png, errors, status = Timeout.timeout(RENDER_TIMEOUT) do
          writer.value
          [output_reader.value, error_reader.value, wait_thr.value]
        end
        raise "SVG render failed: #{errors}" unless status.success?

        png
      rescue StandardError
        begin
          Process.kill('KILL', -wait_thr.pid) if wait_thr.alive?
        rescue Errno::ESRCH
          nil
        end
        raise
      ensure
        stdin.close unless stdin.closed?
        [writer, output_reader, error_reader].each { |thread| join_quietly(thread) }
      end
    end
  end

  def self.quiet_thread(&)
    Thread.new(&).tap { |thread| thread.report_on_exception = false }
  end

  def self.join_quietly(thread)
    thread.join
  rescue *CLOSED_STREAM_ERRORS
    nil
  end

  private_class_method :quiet_thread, :join_quietly
end
