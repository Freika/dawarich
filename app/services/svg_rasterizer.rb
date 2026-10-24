# frozen_string_literal: true

require 'open3'
require 'timeout'

module SvgRasterizer
  CONVERTER = 'rsvg-convert'
  RENDER_TIMEOUT = 10

  def self.call(svg, width:, height:)
    command = [CONVERTER, '-f', 'png', '-w', width.to_s, '-h', height.to_s]
    Open3.popen3(*command, pgroup: true) do |stdin, stdout, stderr, wait_thr|
      writer = Thread.new do
        stdin.write(svg)
        stdin.close
      end
      output_reader = Thread.new { stdout.read }
      error_reader = Thread.new { stderr.read }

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
        writer.join
        output_reader.join
        error_reader.join
      end
    end
  end
end
