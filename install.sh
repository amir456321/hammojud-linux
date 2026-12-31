#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
archive="$PWD/hammojud-source.tar.gz"
expected="6e5ebe060f72f3828cda1efe4cb3df51063dd573083408d594569af1153a4e04"
actual=$(sha256sum "$archive" | cut -d ' ' -f 1)
[[ "$actual" == "$expected" ]] || { echo "Archive checksum mismatch"; exit 1; }
base="${HAMMOJUD_HOME:-$HOME/.local/share/hammojud}"
mkdir -p "$base"
if [[ ! -d "$base/$expected" ]]; then
  tmp=$(mktemp -d "$base/.install.XXXXXX")
  tar -xzf "$archive" -C "$tmp"
  mv "$tmp" "$base/$expected"
fi
cd "$base/$expected"
if [[ -f "$base/.env" && ! -f .env ]]; then
  echo "Existing configuration found at $base/.env. Copy it to $PWD/.env before upgrading."
  exit 1
fi
bash scripts/install.sh
if [[ ! -f "$base/.env" ]]; then
  (umask 077; cp .env "$base/.env")
fi
