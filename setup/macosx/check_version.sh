#!/bin/bash
# Tells the GitHub workflow whether to publish a release: prints tag=... and
# release=true|false. Fails if a version to publish isn't set everywhere.
set -euo pipefail
cd "$(dirname "$0")/../.."

version=$(tr -d '\r\n' < VERSION.txt)
tag="v$version"

release=false
if [ "${GITHUB_REF_TYPE:-}" = tag ]; then
  [ "$GITHUB_REF_NAME" = "$tag" ] || { echo "tag $GITHUB_REF_NAME doesn't match VERSION.txt ($version)" >&2; exit 1; }
  release=true
elif [ "${RELEASE_INPUT:-}" = true ]; then
  release=true
elif [ "${GITHUB_EVENT_NAME:-}" = push ] && [[ "${GITHUB_REF_NAME:-}" =~ ^(main|master)$ ]]; then
  # Exit code 2 means there is no such tag; anything else is a real error.
  rc=0
  git ls-remote --exit-code origin "refs/tags/$tag" > /dev/null || rc=$?
  case $rc in
    0) ;;
    2) release=true ;;
    *) exit "$rc" ;;
  esac
fi

if [ $release = true ]; then
  [[ $version =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "bad version in VERSION.txt: $version" >&2; exit 1; }
  grep -qF "AppVersion = '$version'" main.pas || { echo "main.pas: AppVersion isn't $version" >&2; exit 1; }
  grep -qF "ProductVersion=\"$version\"" transgui.lpi || { echo "transgui.lpi: ProductVersion isn't $version" >&2; exit 1; }
  awk -v v="$version" 'NR == 1 { exit $1 != v }' history.txt || { echo "history.txt doesn't start with $version" >&2; exit 1; }
fi

echo "tag=$tag"
echo "release=$release"
