#!/usr/bin/env bash
# Set the release secrets of prorochestvo/merescan in the "release" environment.
#
# Usage: set-release-secrets.sh <apple|android> <private-dir>
#
# <private-dir> is a directory outside the repository that holds these files.
# Secret values go to `gh secret set` through standard input. The script prints
# secret names and results only.
#
# apple (used by .github/workflows/release.yml)
#   AuthKey.p8                  -> APP_STORE_CONNECT_API_KEY_P8
#   asc-key-id.txt              -> APP_STORE_CONNECT_KEY_ID
#   asc-issuer-id.txt           -> APP_STORE_CONNECT_ISSUER_ID
#   asc-app-id.txt              -> APP_STORE_CONNECT_APP_ID (numeric Apple ID of the app)
#   apple-distribution.p12      -> APPLE_DISTRIBUTION_P12_BASE64 (base64)
#   apple-distribution.pass.txt -> APPLE_DISTRIBUTION_P12_PASSWORD
#   mac-installer.p12           -> MAC_INSTALLER_P12_BASE64 (base64)
#   mac-installer.pass.txt      -> MAC_INSTALLER_P12_PASSWORD
#   macos.provisionprofile      -> MACOS_PROVISIONING_PROFILE_BASE64 (base64)
#
# android (not used by any workflow yet)
#   upload.jks                  -> ANDROID_UPLOAD_KEYSTORE_BASE64 (base64)
#   keystore-password.txt       -> ANDROID_KEYSTORE_PASSWORD
#   key-alias.txt               -> ANDROID_KEY_ALIAS
#   key-password.txt            -> ANDROID_KEY_PASSWORD
#   play-service-account.json   -> PLAY_SERVICE_ACCOUNT_JSON
#
# *.txt files hold one value; line breaks are removed before the value is stored.
set -euo pipefail
set +x

REPO=prorochestvo/merescan
ENVIRONMENT=release
MAX_BYTES=49152 # GitHub limit for one secret: 48 KB

usage() { echo "usage: ${0##*/} <apple|android> <private-dir>" >&2; exit 2; }
[ $# -eq 2 ] || usage
set_name=$1
dir=$2
[ -d "$dir" ] || { echo "not a directory: $dir" >&2; exit 2; }

# Each entry: <file>|<SECRET_NAME>|<mode> where mode is raw, line or base64.
case $set_name in
  apple) entries=(
    "AuthKey.p8|APP_STORE_CONNECT_API_KEY_P8|raw"
    "asc-key-id.txt|APP_STORE_CONNECT_KEY_ID|line"
    "asc-issuer-id.txt|APP_STORE_CONNECT_ISSUER_ID|line"
    "asc-app-id.txt|APP_STORE_CONNECT_APP_ID|line"
    "apple-distribution.p12|APPLE_DISTRIBUTION_P12_BASE64|base64"
    "apple-distribution.pass.txt|APPLE_DISTRIBUTION_P12_PASSWORD|line"
    "mac-installer.p12|MAC_INSTALLER_P12_BASE64|base64"
    "mac-installer.pass.txt|MAC_INSTALLER_P12_PASSWORD|line"
    "macos.provisionprofile|MACOS_PROVISIONING_PROFILE_BASE64|base64"
  ) ;;
  android) entries=(
    "upload.jks|ANDROID_UPLOAD_KEYSTORE_BASE64|base64"
    "keystore-password.txt|ANDROID_KEYSTORE_PASSWORD|line"
    "key-alias.txt|ANDROID_KEY_ALIAS|line"
    "key-password.txt|ANDROID_KEY_PASSWORD|line"
    "play-service-account.json|PLAY_SERVICE_ACCOUNT_JSON|raw"
  ) ;;
  *) usage ;;
esac

# emit <file> <mode>: write the value to standard output.
emit() {
  case $2 in
    raw) cat "$1" ;;
    line) tr -d '\r\n' < "$1" ;;
    base64) base64 < "$1" | tr -d '\n' ;;
  esac
}

# 1. Environment policy: the release environment must exist and accept release tags only.
policy_ok() {
  local env_json policies
  env_json=$(gh api "repos/$REPO/environments/$ENVIRONMENT") || return 1
  [ "$(jq -r '.deployment_branch_policy.custom_branch_policies' <<<"$env_json")" = true ] || return 1
  [ "$(jq -r '.deployment_branch_policy.protected_branches' <<<"$env_json")" = false ] || return 1
  policies=$(gh api "repos/$REPO/environments/$ENVIRONMENT/deployment-branch-policies") || return 1
  # Exactly one policy: {name: v_*, type: tag}.
  jq -e '.total_count == 1 and (.branch_policies | length == 1)
    and .branch_policies[0].name == "v_*" and .branch_policies[0].type == "tag"' <<<"$policies" >/dev/null
}
if ! policy_ok; then
  echo "Environment '$ENVIRONMENT' of $REPO is missing or not restricted to release tags (v_*). No secret was set." >&2
  exit 1
fi
echo "Environment policy: ok"

# 2. Validate every input before any write.
failed=0
for entry in "${entries[@]}"; do
  IFS='|' read -r file name mode <<<"$entry"
  path="$dir/$file"
  if [ ! -s "$path" ]; then
    echo "missing or empty: $file ($name)" >&2
    failed=1
    continue
  fi
  size=$(emit "$path" "$mode" | wc -c | tr -d ' ')
  if [ "$mode" != base64 ] && [ -z "$(emit "$path" "$mode" | tr -d '[:space:]')" ]; then
    echo "empty after trimming: $file ($name)" >&2
    failed=1
    continue
  fi
  if [ "$size" -gt "$MAX_BYTES" ]; then
    echo "too large for a GitHub secret: $file ($name): $size bytes" >&2
    failed=1
  fi
done
[ "$failed" -eq 0 ] || { echo "Input validation failed. No secret was set." >&2; exit 1; }

# 3. Write. Values travel through standard input only.
for entry in "${entries[@]}"; do
  IFS='|' read -r file name mode <<<"$entry"
  if emit "$dir/$file" "$mode" | gh secret set "$name" --env "$ENVIRONMENT" --repo "$REPO" >/dev/null; then
    echo "set: $name"
  else
    echo "FAILED: $name" >&2
    exit 1
  fi
done
echo "Done: $set_name"
