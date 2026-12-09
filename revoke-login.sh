#!/usr/bin/env bash
# Revokes the Google login and deletes the local credential. The entrypoint runs
# it on exit; in psql mode, the psqlrc also runs it right after psql logs in.
set -uo pipefail

ADC="${HOME}/.config/gcloud/application_default_credentials.json"

[[ -f "${ADC}" ]] || exit 0
# Revoking the refresh token at Google also invalidates the access tokens
# minted from it, so a copied ADC file or token is useless afterwards.
cmd=(gcloud auth application-default revoke --quiet)
printf -v quoted ' %q' "${cmd[@]}"
printf '\n$ %s\n\n' "${quoted# }" >&2
if "${cmd[@]}" >/dev/null 2>&1; then
  echo "Revoked the Google login." >&2
else
  rm -f "${ADC}"
  echo "warning: could not revoke the Google login; deleted the local credential." >&2
  echo "warning: revoke it at https://myaccount.google.com/connections" >&2
fi
