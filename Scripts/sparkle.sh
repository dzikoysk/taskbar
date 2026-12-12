#!/bin/bash
set -euo pipefail

version=2.10.1
digest=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
cache="$(cd "$(dirname "$0")/.." && pwd)/.build"
archive="$cache/Sparkle-$version.tar.xz"
mkdir -p "$cache"
verify() {
    printf '%s  %s\n' "$digest" "$1" | shasum -a 256 -c - >&2
}
if [[ ! -f "$archive" ]]; then
    tmp="$(mktemp "$cache/.sparkle.XXXXXXXX")"
    trap 'rm -f -- "$tmp"' EXIT
    curl -fsSL --proto '=https' --proto-redir '=https' \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$tmp"
    verify "$tmp"
    mv "$tmp" "$archive"
fi
verify "$archive"
mkdir "$1"
tar -xf "$archive" -C "$1" Sparkle.framework bin LICENSE
