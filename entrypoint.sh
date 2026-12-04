#!/usr/bin/env bash
# Logs in with Google inside the container, starts cloud-sql-proxy, then runs
# the requested mode. The credentials live only in this container's filesystem.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: <image> [MODE] [ARGS...]

Modes:
  psql [ARGS...]   Open psql through the proxy (default). ARGS go to psql.
  pgcli [ARGS...]  Open pgcli through the proxy. ARGS go to pgcli.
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

login() {
  # A restarted container (docker start -ai) still holds the ADC file from
  # the previous run; minting a token proves its refresh token still works.
  # The file test comes first: without the file, gcloud spends ~12s probing
  # for a GCE metadata server before it fails.
  local adc="${HOME}/.config/gcloud/application_default_credentials.json"
  if [[ -f "${adc}" ]] &&
    gcloud auth application-default print-access-token >/dev/null 2>&1; then
    echo "Reusing the existing Google login." >&2
    return
  fi
  # --no-launch-browser prints a URL and reads the code back, so the flow
  # works in a container with no browser and needs only --tty --interactive.
  gcloud auth application-default login --no-launch-browser ||
    die "Google login failed"
}

proxy_args() {
  local args=(--enable-builtin-metrics=false --auto-iam-authn --port "${PROXY_PORT}")
  [[ "${PRIVATE_IP}" == "true" ]] && args+=(--private-ip)
  args+=("$@" "${CONNECTION_NAME}")
  printf '%s\n' "${args[@]}"
}

log_proxy_command() {
  local quoted
  printf -v quoted ' %q' "$@"
  echo "" >&2
  echo "cloud-sql-proxy${quoted}" >&2
}

start_proxy_in_background() {
  local log=/tmp/cloud-sql-proxy.log
  mapfile -t args < <(proxy_args)
  # Truncate before starting: on a restart the old log already says "ready",
  # and the background redirect may not have truncated it yet.
  : >"${log}"
  log_proxy_command "${args[@]}"
  cloud-sql-proxy "${args[@]}" >"${log}" 2>&1 &
  PROXY_PID=$!
  trap 'kill "${PROXY_PID}" 2>/dev/null || true' EXIT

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
psql | pgcli | proxy | shell) ;;
*)
  usage >&2
  exit 2
  ;;
esac

[[ -n "${CONNECTION_NAME:-}" ]] || die "CONNECTION_NAME is not set"
[[ "${mode}" == "proxy" ]] || require_db_env
[[ -t 0 ]] || die "run the container with --interactive --tty, the Google login asks for a code"

login

case "${mode}" in
psql)
  start_proxy_in_background
  # Not exec: the EXIT trap must stop the proxy when psql ends.
  psql "host=127.0.0.1 port=${PROXY_PORT} user=${DB_USER} dbname=${DB_NAME}" "$@"
  ;;
pgcli)
  start_proxy_in_background
  pgcli -h 127.0.0.1 -p "${PROXY_PORT}" -U "${DB_USER}" -d "${DB_NAME}" "$@"
  ;;
shell)
  start_proxy_in_background
  export PGHOST=127.0.0.1 PGPORT="${PROXY_PORT}" PGUSER="${DB_USER}" PGDATABASE="${DB_NAME}"
  echo "Proxy is running. psql connects with the PG* variables already set." >&2
  bash -i
  ;;
proxy)
  mapfile -t args < <(proxy_args --address 0.0.0.0)
  log_proxy_command "${args[@]}"
  exec cloud-sql-proxy "${args[@]}"
  ;;
esac
