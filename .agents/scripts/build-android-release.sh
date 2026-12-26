#!/usr/bin/env bash
# Build the signed Android App Bundle for a release tag (first manual Play upload).
#
# Usage: build-android-release.sh <tag> <signing-dir>
#
# <signing-dir> is a private directory outside the repository. It holds:
#   upload.jks    the upload keystore
#   signing.env   KEYSTORE_PASSWORD, KEY_ALIAS, KEY_PASSWORD
#                 Format: KEY=value, one per line, no quoting. The file is read as data,
#                 never sourced. Blank lines and lines that start with # are ignored.
# The script never prints these values. The AAB path is build/app/outputs/bundle/release/.
set -euo pipefail

usage() { echo "usage: ${0##*/} <tag> <signing-dir>" >&2; exit 2; }
[ $# -eq 2 ] || usage
tag=$1
dir=$(cd "$2" 2>/dev/null && pwd) || { echo "not a directory: $2" >&2; exit 1; }

root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
[ -f "$dir/upload.jks" ] || { echo "missing $dir/upload.jks" >&2; exit 1; }
[ -f "$dir/signing.env" ] || { echo "missing $dir/signing.env" >&2; exit 1; }

versions=$("$root/.agents/scripts/release-version.sh" "$tag" "$root/pubspec.yaml")
get() { printf '%s\n' "$versions" | sed -n "s/^$1=//p"; }

# Keep tracing off while the secrets are loaded. Passwords reach Gradle through the
# environment, not through the process arguments.
set +x
KEYSTORE_PASSWORD='' KEY_ALIAS='' KEY_PASSWORD=''
while IFS='=' read -r k v || [ -n "$k" ]; do
  case $k in
    KEYSTORE_PASSWORD) KEYSTORE_PASSWORD=$v ;;
    KEY_ALIAS) KEY_ALIAS=$v ;;
    KEY_PASSWORD) KEY_PASSWORD=$v ;;
  esac
done < "$dir/signing.env"
for v in KEYSTORE_PASSWORD KEY_ALIAS KEY_PASSWORD; do
  [ -n "${!v:-}" ] || { echo "$v is empty in $dir/signing.env" >&2; exit 1; }
done
export MERESCAN_KEYSTORE_PASSWORD=$KEYSTORE_PASSWORD
export MERESCAN_KEY_PASSWORD=$KEY_PASSWORD
unset KEYSTORE_PASSWORD KEY_PASSWORD

cd "$root"
flutter build appbundle --release \
  --build-name="$(get BUILD_NAME)" \
  --build-number="$(get ANDROID_VERSION_CODE)" \
  -Pmerescan.keystoreFile="$dir/upload.jks" \
  -Pmerescan.keyAlias="$KEY_ALIAS"
