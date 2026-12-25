# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'tempfile'
require 'yaml'

RSpec.describe 'Release notification summary' do
  let(:script) do
    workflow = YAML.safe_load_file(File.expand_path('../../.github/workflows/release_notifications.yml', __dir__))
    workflow.dig('jobs', 'notify', 'steps').find { |step| step['id'] == 'summary' }.fetch('run')
  end

  def summary(notes)
    Tempfile.create do |output|
      env = { 'NOTES' => notes, 'GITHUB_OUTPUT' => output.path }
      _, error, status = Open3.capture3(env, 'bash', '-e', '-c', script)
      expect(status).to be_success, error
      output.read.strip
    end
  end

  it 'announces a single fix without aborting the job' do
    expect(summary("### Fixed\n- A fix\n### Upgrade notes\n- No migrations")).to eq('summary=1 fix')
  end

  it 'mixes singular and plural counts in announcement order' do
    notes = "### Fixed\n- A\n- B\n### Changed\n- C\n### Added\n- D\n### Removed\n- E\n- F"
    expect(summary(notes)).to eq('summary=1 new feature, 2 fixes, 1 improvement, 2 removals')
  end

  it 'falls back to a general summary when no counted sections are present' do
    expect(summary("### Security\n- A patch")).to eq('summary=various updates')
  end
end
