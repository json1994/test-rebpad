#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
HOST_DIR="$ROOT_DIR/RePad-Host"

if [ ! -d "$HOST_DIR/.git" ]; then
  echo "Error: $HOST_DIR is not a git repo" >&2
  exit 1
fi

echo "v2026.1210.14002" > "$SCRIPT_DIR/UPSTREAM_REF"

git -C "$HOST_DIR" diff > "$SCRIPT_DIR/repad-host.patch"

mkdir -p "$SCRIPT_DIR/files/src/platform"
cp "$HOST_DIR/src/platform/ch9329_backend.h" "$SCRIPT_DIR/files/src/platform/ch9329_backend.h"
cp "$HOST_DIR/src/platform/ch9329_backend.cpp" "$SCRIPT_DIR/files/src/platform/ch9329_backend.cpp"

echo "Synced RePad-Host patches:"
wc -l "$SCRIPT_DIR/repad-host.patch" "$SCRIPT_DIR/files/src/platform/ch9329_backend.h" "$SCRIPT_DIR/files/src/platform/ch9329_backend.cpp"
