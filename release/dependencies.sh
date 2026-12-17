#!/bin/bash
# Only the official, pinned arm64 build inputs. Use a private per-checkout cache.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
mkdir -p .build
cd .build
fetch() {
    local file="$1" digest="$2" url="$3"
    if [[ ! -f "$file" ]]; then
        local tmp
        tmp="$(mktemp "./input.XXXXXXXX")"
        curl --fail --silent --show-error --location --proto '=https' --retry 2 "$url" -o "$tmp"
        echo "$digest  $tmp" | /usr/bin/shasum -a 256 -c -
        mv "$tmp" "$file"
    fi
    echo "$digest  $file" | /usr/bin/shasum -a 256 -c -
}
fetch Python-3.12.16.tar.gz 608715a9847420a9928bdf8d2fb8138b85fdd688880a5f957c25513160597255 \
  'https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.12.16%2B20261215-aarch64-apple-darwin-install_only_stripped.tar.gz'
fetch Sparkle-2.11.0.tar.xz 34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e \
  'https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-2.11.0.tar.xz'
