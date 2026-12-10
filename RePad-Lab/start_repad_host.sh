#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_MACOS_DIR="${ROOT_DIR}/RePad-Host/build/Sunshine.app/Contents/MacOS"
APP_ASSETS_DIR="${ROOT_DIR}/RePad-Host/build/Sunshine.app/Contents/Resources/assets"
SUNSHINE_BIN="${APP_MACOS_DIR}/Sunshine"

if [[ ! -x "${SUNSHINE_BIN}" ]]; then
  echo "Sunshine binary not found: ${SUNSHINE_BIN}" >&2
  exit 1
fi

# Ensure macOS default apps.json is present in bundle Resources/assets
if [[ ! -f "${APP_ASSETS_DIR}/apps.json" && -f "${ROOT_DIR}/RePad-Host/src_assets/macos/assets/apps.json" ]]; then
  cp "${ROOT_DIR}/RePad-Host/src_assets/macos/assets/apps.json" "${APP_ASSETS_DIR}/apps.json"
fi

export REPAD_CH9329_PORT="${REPAD_CH9329_PORT:-auto}"
export REPAD_CH9329_BAUD="${REPAD_CH9329_BAUD:-115200}"
export REPAD_CH9329_WAIT_ACK="${REPAD_CH9329_WAIT_ACK:-1}"

echo "Starting RePad-Host (Sunshine + CH9329F)"
echo "  REPAD_CH9329_PORT=${REPAD_CH9329_PORT}"
echo "  REPAD_CH9329_BAUD=${REPAD_CH9329_BAUD}"
echo "  Web UI: https://localhost:47990"

cd "${APP_MACOS_DIR}"
exec "./Sunshine" "$@"
