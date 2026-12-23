# frozen_string_literal: true

require 'spec_helper'
require 'open3'

RSpec.describe 'Web entrypoint database diagnostics' do
  let(:function) do
    File.read(File.expand_path('../../docker/web-entrypoint.sh', __dir__))
        .split('create_database() {', 2).last.split("\n# Step 1:", 2).first
        .prepend('create_database() {')
  end

  def run_database(check, host: 'localhost')
    stubs = <<~SH
      createdb() { echo 'database already exists' >&2; return 1; }
      psql() { #{check}; }
      attempt=0
      sleep() { attempt=$((attempt + 1)); [ "$attempt" -lt 2 ] || exit 42; }
    SH
    Open3.capture3('sh', '-c',
                   "set -e\n#{stubs}\n#{function}\ncreate_database dawarich_test_3105 secret #{host} 5432 postgres")
  end

  it 'prints the connection error before retrying without exposing the password' do
    _, stderr, status = run_database("echo 'connection refused' >&2; return 1")
    expect(status.exitstatus).to eq(42)
    expect(stderr).to include('connection refused', 'unavailable - retrying')
    expect(stderr).not_to include('secret', 'database already exists')
  end

  it 'explains a rejected Compose password once while preserving errors and retries' do
    _, stderr, status = run_database("echo 'password authentication failed for user postgres' >&2; return 1",
                                     host: 'dawarich_db')

    expect(status.exitstatus).to eq(42)
    expect(stderr.scan('password authentication failed').size).to eq(2)
    expect(stderr.scan('POSTGRES_PASSWORD').size).to eq(1)
    expect(stderr).to include('DATABASE_PASSWORD', 'current password', 'existing', 'volume')
    expect(stderr).not_to include('secret')
  end

  it 'does not suggest Compose passwords for network failures or external databases' do
    _, network_error, = run_database("echo 'connection refused' >&2; return 1", host: 'dawarich_db')
    _, external_error, = run_database("echo 'password authentication failed' >&2; return 1")

    expect(network_error).to include('connection refused')
    expect(external_error).to include('password authentication failed')
    expect(network_error + external_error).not_to include('POSTGRES_PASSWORD')
  end

  it 'preserves PostgreSQL warnings on a successful connection' do
    _, stderr, status = run_database("echo 'WARNING: collation version mismatch' >&2; return 0")

    expect(status).to be_success
    expect(stderr).to eq("WARNING: collation version mismatch\n")
  end

  it 'keeps stderr quiet when the database already exists and is reachable' do
    _, stderr, status = run_database('return 0')
    expect(status).to be_success
    expect(stderr).to be_empty
  end
end
