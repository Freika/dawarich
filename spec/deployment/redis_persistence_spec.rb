# frozen_string_literal: true

require 'spec_helper'
require 'shellwords'
require 'yaml'

RSpec.describe 'Redis in the shipped compose files' do
  root = File.expand_path('../..', __dir__)
  redis_services = Dir.glob("#{root}/{docker,.devcontainer}/**/*.{yml,yaml}").sort.flat_map do |path|
    services = YAML.safe_load_file(path)['services'] || {}
    services.values.select { |service| service['image'].to_s.start_with?('redis:') }
            .map { |service| [path.delete_prefix("#{root}/"), service] }
  end

  def words(command)
    command.is_a?(Array) ? command : Shellwords.split(command)
  end

  it 'covers every file that ships a Redis service' do
    expect(redis_services.map(&:first)).to contain_exactly(
      '.devcontainer/docker-compose.yml',
      'docker/docker-compose.yml',
      'docker/stores/caprover/dawarich.yml',
      'docker/stores/casaos/docker-compose.yml',
      'docker/stores/coolify/dawarich.yaml',
      'docker/stores/dokploy/docker-compose.yml',
      'docker/stores/umbrel/docker-compose.yml'
    )
  end

  redis_services.each do |path, service|
    describe path do
      it 'writes a snapshot at most once an hour' do
        rules = words(service.fetch('command')).each_cons(3).select { |flag, *| flag == '--save' }

        expect(rules).to eq([%w[--save 3600 1]])
      end

      # The CapRover template ships no healthcheck.
      next if path == 'docker/stores/caprover/dawarich.yml'

      it 'checks health with a read-only ping that exits non-zero on an error reply' do
        check = service.dig('healthcheck', 'test')

        expect(check.first(2)).to eq(%w[CMD redis-cli])
        expect(check).to include('-e')
        expect(check.last).to eq('ping')
        expect(check).not_to include('incr')
      end
    end
  end
end
