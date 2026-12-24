#!/bin/sh

sanitize_integer_env() {
  _name="$1"
  _default="$2"
  eval "_value=\${$_name:-}"

  case "$_value" in
    '' | auto) ;;
    *[!0-9]*)
      echo "⚠️ $_name='$_value' is not an integer (compose variable interpolation may have failed) — falling back to $_default" >&2
      eval "export $_name=$_default"
      ;;
  esac

  unset _name _default _value
}

# Secrets that can be read from a file, for example a Docker secret: set
# <NAME>_FILE to the path. This is an explicit list because unrelated variables,
# such as SSL_CERT_FILE, also end in _FILE and must stay untouched.
FILE_SECRETS="
DATABASE_PASSWORD
DATABASE_URL
REDIS_URL
SECRET_KEY_BASE
JWT_SECRET_KEY
AUTH_JWT_SECRET_KEY
OTP_ENCRYPTION_PRIMARY_KEY
OTP_ENCRYPTION_DETERMINISTIC_KEY
OTP_ENCRYPTION_KEY_DERIVATION_SALT
ARCHIVE_ENCRYPTION_KEY
SMTP_PASSWORD
OIDC_CLIENT_SECRET
GITHUB_OAUTH_CLIENT_SECRET
GOOGLE_OAUTH_CLIENT_SECRET
APPLE_WEB_P8_BASE64
AWS_ACCESS_KEY_ID
AWS_SECRET_ACCESS_KEY
PHOTON_API_KEY
NOMINATIM_API_KEY
GEOAPIFY_API_KEY
LOCATIONIQ_API_KEY
SIDEKIQ_PASSWORD
METRICS_PASSWORD
SENTRY_DSN
SUBSCRIPTION_WEBHOOK_SECRET
PARTNERO_API_KEY
POSTHOG_API_KEY
POSTHOG_PERSONAL_API_KEY
RYBBIT_API_KEY
"

# Exports each secret from its <NAME>_FILE. Setting both <NAME> and <NAME>_FILE
# stops the container with an error, and so does a file that cannot be used.
#
# Call this before dropping privileges: the file may be readable by root only.
# <NAME>_FILE is unset once read, so the re-executed entrypoint skips it.
load_secrets_from_files() {
  _lf='
'
  for _name in $FILE_SECRETS; do
    eval "_file=\${${_name}_FILE:-}"
    [ -n "$_file" ] || continue

    eval "_value=\${$_name:-}"
    if [ -n "$_value" ]; then
      echo "❌ Both $_name and ${_name}_FILE are set, but only one of them can be." >&2
      echo "To use the file, remove $_name from docker-compose.yml, which may set it by default." >&2
      exit 1
    fi

    if [ ! -e "$_file" ]; then
      echo "❌ ${_name}_FILE points to $_file, which does not exist in the container." >&2
      echo "Check the path, and that docker-compose.yml adds the secret to this service." >&2
      exit 1
    fi
    if [ -d "$_file" ]; then
      echo "❌ ${_name}_FILE points to $_file, which is a directory." >&2
      echo "Docker may have created it because the file is missing on the host. Replace it with the file, then recreate the container." >&2
      exit 1
    fi
    # Files saved on Windows have \r before each newline.
    if ! _value="$(tr -d '\r' < "$_file")"; then
      echo "❌ ${_name}_FILE points to $_file, which user $(id -u) cannot read." >&2
      echo "Make the file on the host readable by that user." >&2
      exit 1
    fi

    # A secret is the first line of its file. initdb reads the database password
    # the same way, so both containers can share a file. The Apple key is the
    # exception: base64 output is wrapped into several lines.
    if [ "$_name" != APPLE_WEB_P8_BASE64 ]; then
      _value="${_value%%"$_lf"*}"
    fi

    if [ -z "$_value" ]; then
      echo "❌ ${_name}_FILE points to $_file, whose first line is empty." >&2
      echo "Put the secret on the first line, or remove ${_name}_FILE from docker-compose.yml." >&2
      exit 1
    fi

    export "$_name=$_value"
    unset "${_name}_FILE"
    echo "🔐 Loaded $_name from a file"
  done

  unset _name _file _value _lf
}

env_value_is_truthy() {
  case "$(printf '%s' "$1" | tr -d "\"'" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')" in
    true | 1 | yes | on | t) return 0 ;;
  esac

  return 1
}

warn_if_development_env() {
  if [ "${RAILS_ENV:-${RACK_ENV:-development}}" = "development" ] && env_value_is_truthy "${SELF_HOSTED-true}"; then
    cat >&2 <<'EOF'
⚠️ Dawarich is running with RAILS_ENV=development ⚠️
Development mode is meant for working on Dawarich itself: code is loaded on
demand and reloaded when it changes, and every SQL query is logged at debug
level together with the line of code that ran it.

Self-hosted instances should run with RAILS_ENV=production, the default in
docker/docker-compose.yml since Dawarich 1.3.0. Compose files from earlier
versions default to development, so set RAILS_ENV=production explicitly for
both the app and the Sidekiq container.

Read this before switching an existing instance:
https://dawarich.app/docs/self-hosting/environment-variables/#switching-an-existing-instance-to-production
EOF
  fi
}

# gosu sets HOME=/ for a PUID/PGID that has no /etc/passwd entry, and Bundler
# then warns on every start that `/` is not writable (#3917).
ensure_writable_home() {
  [ -w "${HOME:-/}" ] || export HOME="$APP_PATH/tmp"
}
