#!/bin/bash
# Publishes Release/*.dmg as the release $tag of a commit. Used by the GitHub workflow.
set -euo pipefail
cd "$(dirname "$0")/../.."

commit=$1
notes=$(mktemp)
ls Release/*"${tag#v}"*.dmg > /dev/null # the app must have the version of the tag
(cd Release && shasum -a 256 ./*.dmg > SHA256SUMS.txt)
awk '/^[0-9]/ { n++ } n == 1' history.txt | tr -d '\r' > "$notes"
printf '\nThe app is not notarized. On first launch, allow it in System Settings > Privacy & Security > Open Anyway.\n' >> "$notes"
gh release create "$tag" --repo "$GITHUB_REPOSITORY" --target "$commit" Release/*.dmg Release/SHA256SUMS.txt \
  --title "$tag" --notes-file "$notes"
