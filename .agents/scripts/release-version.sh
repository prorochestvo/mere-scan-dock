#!/usr/bin/env bash
# Validate a release tag and print the release versions as KEY=value lines.
#
# Usage: release-version.sh <tag> [pubspec-path]
#
# Tag format: v_YYYY.NNN or v_YYYY.NNN.stage (NNN is 001-999).
#   BUILD_NAME           marketing version from pubspec.yaml (without the +build part)
#   APPLE_BUILD_NUMBER   YEAR.NNN.PHASE as decimal integers (CFBundleVersion)
#   ANDROID_VERSION_CODE YEAR * 10000 + NNN * 10 + PHASE
#   PHASE                0 for a stage tag, 1 for a production tag
#   IS_STAGE             true or false
# Example: v_2026.001.stage -> 2026.1.0 and 20260010; v_2026.001 -> 2026.1.1 and 20260011.
set -euo pipefail

usage() { echo "usage: ${0##*/} <tag> [pubspec-path]" >&2; exit 2; }
[ $# -ge 1 ] && [ $# -le 2 ] || usage

tag=$1
pubspec=${2:-$(dirname "$0")/../../pubspec.yaml}

if [[ ! $tag =~ ^v_([1-9][0-9]{3})\.([0-9]{3})(\.stage)?$ ]]; then
  echo "invalid release tag: $tag" >&2
  exit 1
fi
year=${BASH_REMATCH[1]}
seq=$((10#${BASH_REMATCH[2]}))
if [ "$seq" -eq 0 ]; then
  echo "sequence number 000 is not allowed: $tag" >&2
  exit 1
fi
if [ -n "${BASH_REMATCH[3]}" ]; then phase=0; is_stage=true; else phase=1; is_stage=false; fi

build_name=$(sed -n '/^version:/{s/^version:[[:space:]]*\([0-9][0-9.]*\).*/\1/p;q;}' "$pubspec")
if [ -z "$build_name" ]; then
  echo "cannot read version from $pubspec" >&2
  exit 1
fi

echo "BUILD_NAME=$build_name"
echo "APPLE_BUILD_NUMBER=$year.$seq.$phase"
echo "ANDROID_VERSION_CODE=$((year * 10000 + seq * 10 + phase))"
echo "PHASE=$phase"
echo "IS_STAGE=$is_stage"
