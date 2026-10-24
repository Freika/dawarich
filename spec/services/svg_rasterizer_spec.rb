# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe SvgRasterizer do
  let(:svg) { '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20"/></svg>' }

  it 'renders PNG bytes at the requested size' do
    png = described_class.call(svg, width: 40, height: 20)

    expect(png.b).to start_with("\x89PNG\r\n\x1A\n".b)
    expect(png.byteslice(16, 8).unpack('NN')).to eq([40, 20])
  end

  it 'raises when the converter fails' do
    expect { described_class.call('not svg', width: 40, height: 20) }.to raise_error(RuntimeError, /SVG render failed/)
  end

  it 'terminates a renderer that exceeds its timeout' do
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, 'renderer.pid')
      converter = File.join(dir, 'rsvg-convert')
      File.write(converter, "#!/bin/sh\necho $$ > #{pid_file}\nsleep 30\n")
      File.chmod(0o755, converter)
      stub_const('SvgRasterizer::CONVERTER', converter)
      stub_const('SvgRasterizer::RENDER_TIMEOUT', 1)

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { described_class.call(svg, width: 40, height: 20) }.to raise_error(Timeout::Error)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      expect(elapsed).to be < 3
      expect { Process.kill(0, File.read(pid_file).to_i) }.to raise_error(Errno::ESRCH)
    end
  end
end
