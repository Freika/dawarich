# frozen_string_literal: true

require 'spec_helper'
require 'base64'
require 'open3'
require 'tmpdir'

RSpec.describe 'Entrypoint secrets from files' do
  let(:root) { File.expand_path('../..', __dir__) }
  let(:guard_path) { File.join(root, 'docker/entrypoint-env-guard.sh') }
  let(:dir) { Dir.mktmpdir }

  after { FileUtils.remove_entry(dir) }

  def secret_file(content)
    File.join(dir, 'secret').tap { |path| File.write(path, content) }
  end

  # Runs without the variables of the test process: CI sets DATABASE_PASSWORD
  # and others, which would conflict with their _FILE versions.
  def run_script(env, script)
    Open3.capture3({ 'PATH' => ENV.fetch('PATH') }.merge(env), 'sh', '-e', '-c', script, unsetenv_others: true)
  end

  def load_secrets(env, print:)
    script = ". #{guard_path}; load_secrets_from_files >&2; printf '%s' \"${#{print}-unset}\""
    run_script(env, script)
  end

  def supported_secrets
    stdout, = Open3.capture2('sh', '-c', ". #{guard_path}; echo $FILE_SECRETS")
    stdout.split
  end

  it 'exports every supported secret from its file' do
    expect(supported_secrets).not_to be_empty

    supported_secrets.each do |name|
      stdout, = load_secrets({ "#{name}_FILE" => secret_file("value of #{name}\n") }, print: name)
      expect(stdout).to eq("value of #{name}")
    end
  end

  it 'stops with an error when both the variable and its file are set' do
    env = { 'DATABASE_PASSWORD' => 'hunter2', 'DATABASE_PASSWORD_FILE' => secret_file('from-file') }

    stdout, stderr, status = load_secrets(env, print: 'DATABASE_PASSWORD')
    expect(status).not_to be_success
    expect(stdout).to be_empty
    expect(stderr).to include('Both DATABASE_PASSWORD and DATABASE_PASSWORD_FILE are set')
    expect(stderr).to include('remove DATABASE_PASSWORD from docker-compose.yml')
    expect(stderr).not_to include('hunter2')
  end

  it 'reads the file when the plain variable is empty' do
    env = { 'DATABASE_PASSWORD' => '', 'DATABASE_PASSWORD_FILE' => secret_file('from-file') }

    expect(load_secrets(env, print: 'DATABASE_PASSWORD').first).to eq('from-file')
  end

  it 'keeps the plain variable when no file is set' do
    ['', nil].each do |file|
      env = { 'DATABASE_PASSWORD' => 'password', 'DATABASE_PASSWORD_FILE' => file }
      expect(load_secrets(env, print: 'DATABASE_PASSWORD').first).to eq('password')
    end
  end

  it 'leaves unrelated _FILE variables alone' do
    path = secret_file('certificate')

    expect(load_secrets({ 'SSL_CERT_FILE' => path }, print: 'SSL_CERT_FILE').first).to eq(path)
    expect(load_secrets({ 'SSL_CERT_FILE' => path }, print: 'SSL_CERT').first).to eq('unset')
  end

  it 'takes special characters literally' do
    value = %q(  p@ss $HOME `id` $(id) "quoted" 'single' \n * = )

    env = { 'SMTP_PASSWORD_FILE' => secret_file("#{value}\n") }
    expect(load_secrets(env, print: 'SMTP_PASSWORD').first).to eq(value)
  end

  it 'uses the first line, with Unix or Windows line endings' do
    contents = ["secret\n", "secret\n\n", "secret\r\n", "secret\r\n\r\n", "secret\nnote\n", "secret\r\nnote\r\n"]

    contents.each do |content|
      %w[DATABASE_PASSWORD SMTP_PASSWORD].each do |name|
        expect(load_secrets({ "#{name}_FILE" => secret_file(content) }, print: name).first).to eq('secret')
      end
    end
  end

  it 'keeps every line of the Apple key, which base64 wraps' do
    key = 'private key ' * 20

    [Base64.encode64(key), Base64.encode64(key).gsub("\n", "\r\n"), Base64.strict_encode64(key)].each do |content|
      stdout, = load_secrets({ 'APPLE_WEB_P8_BASE64_FILE' => secret_file(content) }, print: 'APPLE_WEB_P8_BASE64')
      expect(Base64.decode64(stdout)).to eq(key)
    end
  end

  it 'does not print the secret' do
    _, stderr, = load_secrets({ 'SMTP_PASSWORD_FILE' => secret_file('hunter2') }, print: 'SMTP_PASSWORD')

    expect(stderr).to include('SMTP_PASSWORD')
    expect(stderr).not_to include('hunter2')
  end

  it 'does not need the file again after the entrypoint re-executes as another user' do
    path = secret_file('from-file')
    script = ". #{guard_path}; load_secrets_from_files; rm #{path}; " \
             "exec sh -e -c '. #{guard_path}; load_secrets_from_files; printf \"%s\" \"$DATABASE_PASSWORD\"'"

    stdout, _, status = run_script({ 'DATABASE_PASSWORD_FILE' => path }, script)
    expect(status).to be_success
    expect(stdout).to end_with('from-file')
  end

  it 'stops with an error when the file is unusable' do
    unusable = {
      File.join(dir, 'missing') => 'does not exist',
      dir => 'is a directory',
      secret_file("\nsecret\n") => 'first line is empty'
    }

    unusable.each do |path, reason|
      env = { 'DATABASE_PASSWORD_FILE' => path }

      stdout, stderr, status = load_secrets(env, print: 'DATABASE_PASSWORD')
      expect(status).not_to be_success
      expect(stdout).to be_empty
      expect(stderr).to include('DATABASE_PASSWORD_FILE', path, reason)
    end
  end

  it 'stops with an error when the file cannot be read' do
    skip 'root can read every file' if Process.uid.zero?

    path = secret_file('from-file')
    File.chmod(0o000, path)

    stdout, stderr, status = load_secrets({ 'DATABASE_PASSWORD_FILE' => path }, print: 'DATABASE_PASSWORD')
    expect(status).not_to be_success
    expect(stdout).to be_empty
    expect(stderr).to include('DATABASE_PASSWORD_FILE', path, "user #{Process.uid} cannot read")
  end

  it 'loads secrets before either entrypoint drops privileges' do
    %w[web-entrypoint.sh sidekiq-entrypoint.sh].each do |name|
      script = File.read(File.join(root, 'docker', name))
      expect(script).to match(/^load_secrets_from_files$.*exec gosu/m), name
    end
  end

  it 'documents every supported secret' do
    section = File.read(File.join(root, 'docker/.env.example'))[/^# Supported:.*?\n(?!# )/m]
    documented = section.scan(/[A-Z][A-Z0-9_]{3,}/)

    expect(documented).to match_array(supported_secrets)
  end

  # Names that look like secrets but hold none, are never set on a server, or are
  # not used by Dawarich (RAILS_MASTER_KEY).
  not_secret = %w[
    ALLOW_EMAIL_PASSWORD_LOGIN ALLOW_EMAIL_PASSWORD_REGISTRATION APPLE_WEB_KEY_ID E2E_SEED_API_KEY
    OIDC_TOKEN_ENDPOINT PADDLE_BILLING_CLIENT_TOKEN POSTGRES_PASSWORD RAILS_MASTER_KEY
    SECRET_KEY_BASE_DUMMY TURNSTILE_SITE_KEY
  ]

  it 'supports every secret the app reads from the environment' do
    files = Dir[File.join(root, '{app,config,lib}/**/*.{rb,erb,yml,rake}')]
    names = files.flat_map do |file|
      File.read(file).scan(/\b(?:(?:ENV|env)(?:\.fetch\(|\[)|env_var:)\s*['"]([A-Z][A-Z0-9_]*)['"]/).flatten
    end
    secrets = names.uniq.grep(/SECRET|PASSWORD|TOKEN|_KEY|_SALT|_DSN|_P8_/) - not_secret

    expect(secrets).not_to be_empty
    expect(secrets - supported_secrets).to be_empty
  end
end
