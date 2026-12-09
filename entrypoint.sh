#!/usr/bin/env bash
# Logs in with Google inside the container, starts cloud-sql-proxy, then runs
# the requested mode. The credentials live only in this container's filesystem,
# and the EXIT trap revokes them before the container stops.
set -euo pipefail

ADC="${HOME}/.config/gcloud/application_default_credentials.json"
PROXY_PID=""
SHELL_PID=""

usage() {
  cat <<'EOF'
Usage: <image> [MODE] [ARGS...]

Modes:
  psql [ARGS...]   Open psql through the proxy (default). ARGS go to psql.
  proxy            Run only the proxy, listening on 0.0.0.0:$PROXY_PORT.
  shell            Open bash with the proxy running in the background.

Environment:
  CONNECTION_NAME  Instance connection name, PROJECT:REGION:INSTANCE (required)
  DB_USER          IAM database user, usually your Google email (psql and shell)
  DB_NAME          Database name (psql and shell)
  PROXY_PORT       Local proxy port (default 5432)
  PRIVATE_IP       Connect to the instance private IP (default true)
EOF
}

die() {
  echo "error: $*" >&2
  exit 1
}

cleanup() {
  local status=$?
  set +e
  if [[ -n "${SHELL_PID}" ]]; then
    kill -HUP "${SHELL_PID}" 2>/dev/null
    wait "${SHELL_PID}" 2>/dev/null
  fi
  if [[ -n "${PROXY_PID}" ]]; then
    kill "${PROXY_PID}" 2>/dev/null
    wait "${PROXY_PID}" 2>/dev/null
  fi
  revoke_login
  exit "${status}"
}

revoke_login() {
  [[ -f "${ADC}" ]] || return 0
  # Revoking the refresh token at Google also invalidates the access tokens
  # minted from it, so a copied ADC file or token is useless afterwards.
  local cmd=(gcloud auth application-default revoke --quiet)
  log_command "${cmd[@]}"
  if "${cmd[@]}" >/dev/null 2>&1; then
    echo "Revoked the Google login." >&2
  else
    rm -f "${ADC}"
    echo "warning: could not revoke the Google login; deleted the local credential." >&2
    echo "warning: revoke it at https://myaccount.google.com/connections" >&2
  fi
}

login() {
  # --no-launch-browser prints a URL and reads the code back, so the flow
  # works in a container with no browser and needs only --tty --interactive.
  # Only the scopes the proxy needs, not gcloud's default openid and
  # userinfo.email. gcloud refuses a list without cloud-platform, which the
  # proxy also uses for the Cloud SQL Admin API; sqlservice.login allows the
  # IAM database login.
  local scopes=https://www.googleapis.com/auth/cloud-platform,https://www.googleapis.com/auth/sqlservice.login
  local cmd=(gcloud auth application-default login --no-launch-browser "--scopes=${scopes}")
  log_command "${cmd[@]}"
  "${cmd[@]}" || die "Google login failed"
}

proxy_args() {
  local args=(--enable-builtin-metrics=false --auto-iam-authn --port "${PROXY_PORT}")
  [[ "${PRIVATE_IP}" == "true" ]] && args+=(--private-ip)
  args+=("$@" "${CONNECTION_NAME}")
  printf '%s\n' "${args[@]}"
}

# Prints a command, shell-quoted, before it runs, so the user sees what runs.
log_command() {
  local quoted
  printf -v quoted ' %q' "$@"
  printf '\n$ %s\n\n' "${quoted# }" >&2
}

start_proxy_in_background() {
  local log=/tmp/cloud-sql-proxy.log
  mapfile -t args < <(proxy_args)
  # Truncate before starting: on a restart the old log already says "ready",
  # and the background redirect may not have truncated it yet.
  : >"${log}"
  log_command cloud-sql-proxy "${args[@]}"
  cloud-sql-proxy "${args[@]}" >"${log}" 2>&1 &
  PROXY_PID=$!

  for _ in $(seq 1 60); do
    if ! kill -0 "${PROXY_PID}" 2>/dev/null; then
      cat "${log}" >&2
      die "cloud-sql-proxy exited"
    fi
    if grep -q "ready for new connections" "${log}"; then
      return
    fi
    sleep 0.5
  done
  cat "${log}" >&2
  die "cloud-sql-proxy did not become ready in 30s"
}

require_db_env() {
  [[ -n "${DB_USER:-}" ]] || die "DB_USER is not set"
  [[ -n "${DB_NAME:-}" ]] || die "DB_NAME is not set"
}

mode="${1:-psql}"
[[ $# -gt 0 ]] && shift

case "${mode}" in
-h | --help | help)
  usage
  exit 0
  ;;
psql | proxy | shell) ;;
*)
  usage >&2
  exit 2
  ;;
esac

[[ -n "${CONNECTION_NAME:-}" ]] || die "CONNECTION_NAME is not set"
[[ "${mode}" == "proxy" ]] || require_db_env
[[ -t 0 ]] || die "run the container with --interactive --tty, the Google login asks for a code"

# Bash skips the EXIT trap when an untrapped signal kills it, so turn each
# signal into an exit. tini -g also sends TERM to the client, which then exits.
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

login

# Ctrl-C in the client also reaches this script. From here on it must not
# make the script exit, because the client handles it (psql cancels the query).
# A no-op handler, unlike an ignored signal, is not inherited by the client.
case "${mode}" in
psql)
  start_proxy_in_background
  trap : INT
  # Not exec: the EXIT trap must stop the proxy and revoke the login.
  psql "host=127.0.0.1 port=${PROXY_PORT} user=${DB_USER} dbname=${DB_NAME}" "$@"
  ;;
shell)
  start_proxy_in_background
  export PGHOST=127.0.0.1 PGPORT="${PROXY_PORT}" PGUSER="${DB_USER}" PGDATABASE="${DB_NAME}"
  echo "Proxy is running. psql connects with the PG* variables already set." >&2
  trap : INT
  # An interactive bash moves to its own process group, so tini -g does not
  # reach it, and it ignores TERM. Run it in the background on the terminal
  # and wait: the TERM trap then runs at once and cleanup ends it with HUP.
  # Bash ignores INT and QUIT in background jobs; env restores them, so
  # Ctrl-C still stops the commands run in the shell.
  env --default-signal=INT,QUIT bash -i <&0 &
  SHELL_PID=$!
  wait "${SHELL_PID}"
  ;;
proxy)
  mapfile -t args < <(proxy_args --address 0.0.0.0)
  log_command cloud-sql-proxy "${args[@]}"
  trap : INT
  # Not exec: the EXIT trap must revoke the login when the proxy stops.
  cloud-sql-proxy "${args[@]}"
  ;;
esac
