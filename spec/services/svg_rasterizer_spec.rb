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

  it 'renders text in the bundled card fonts, not a system fallback' do
    text = lambda do |family|
      '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="50">' \
        "<text x=\"5\" y=\"40\" font-family=\"#{family}\" font-size=\"40\">2026</text></svg>"
    end
    fallback = described_class.call(text.call('No Such Font'), width: 200, height: 50)

    expect(described_class.call(text.call('Oswald'), width: 200, height: 50)).not_to eq(fallback)
    expect(described_class.call(text.call('JetBrains Mono'), width: 200, height: 50)).not_to eq(fallback)
  end

  it 'raises when the converter fails' do
    expect { described_class.call('not svg', width: 40, height: 20) }.to raise_error(RuntimeError, /SVG render failed/)
  end

  def with_stalled_converter
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, 'renderer.pid')
      converter = File.join(dir, 'rsvg-convert')
      File.write(converter, "#!/bin/sh\necho $$ > #{pid_file}\nsleep 30\n")
      File.chmod(0o755, converter)
      stub_const('SvgRasterizer::CONVERTER', converter)
      stub_const('SvgRasterizer::RENDER_TIMEOUT', 1)
      yield pid_file
    end
  end

  def expect_timeout_and_dead_renderer(payload, pid_file)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect do
      expect { described_class.call(payload, width: 40, height: 20) }.to raise_error(Timeout::Error)
    end.not_to output.to_stderr
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    expect(elapsed).to be < 3
    expect { Process.kill(0, File.read(pid_file).to_i) }.to raise_error(Errno::ESRCH)
  end

  it 'terminates a renderer that exceeds its timeout' do
    with_stalled_converter { |pid_file| expect_timeout_and_dead_renderer(svg, pid_file) }
  end

  it 'times out cleanly when a stalled renderer never reads a payload larger than the pipe buffer' do
    payload = svg.sub('</svg>', "<!-- #{'x' * 400_000} --></svg>")

    with_stalled_converter { |pid_file| expect_timeout_and_dead_renderer(payload, pid_file) }
  end
end
