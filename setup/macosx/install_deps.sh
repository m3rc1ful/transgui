#!/bin/bash
# Installs the native Apple silicon toolchain: Free Pascal and OpenSSL from
# Homebrew, plus a Lazarus source checkout (Homebrew's Lazarus was Intel-only).

set -euo pipefail

lazarus_tag="lazarus_4_8"
lazarus_commit="62c14a4d18c81f222127d42ce9b89b922c63fcbf"
lazarus_dir="${LAZARUS_DIR:-$HOME/lazarus}"

brew install fpc openssl@3

if [ ! -d "$lazarus_dir" ]; then
  git clone --quiet --depth 1 --branch "$lazarus_tag" https://gitlab.com/freepascal.org/lazarus/lazarus.git "$lazarus_dir"
  if [ "$(git -C "$lazarus_dir" rev-parse HEAD)" != "$lazarus_commit" ]; then
    echo >&2 "Unexpected commit for $lazarus_tag"
    rm -rf "$lazarus_dir"
    exit 1
  fi
fi

if [ ! -x "$lazarus_dir/lazbuild" ]; then
  make -C "$lazarus_dir" lazbuild OPT="-XR$(xcrun --show-sdk-path)"
fi
