#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DESKTOP_APP_SRC="$SCRIPT_DIR/build/RePadDesktop.app"
SUNSHINE_APP_SRC="$ROOT_DIR/RePad-Host/build/Sunshine.app"
SUNSHINE_APPS_JSON_SRC="$ROOT_DIR/RePad-Host/src_assets/macos/assets/apps.json"

DIST_DIR="$SCRIPT_DIR/dist"
STAGE_DIR="$DIST_DIR/dmg_stage"
SUNSHINE_WORK="$DIST_DIR/Sunshine_work.app"
APP_OUT="$DIST_DIR/RePadDesktop.app"
DMG_OUT="$DIST_DIR/RePadDesktop-macOS-arm64.dmg"
MACDEPLOYQT="/opt/homebrew/bin/macdeployqt"

if [ ! -d "$DESKTOP_APP_SRC" ]; then
  echo "Error: $DESKTOP_APP_SRC not found. Build RePad-Desktop first." >&2
  exit 1
fi
if [ ! -d "$SUNSHINE_APP_SRC" ]; then
  echo "Error: $SUNSHINE_APP_SRC not found. Build RePad-Host first." >&2
  exit 1
fi
if [ ! -x "$MACDEPLOYQT" ]; then
  echo "Error: macdeployqt not found at $MACDEPLOYQT" >&2
  exit 1
fi

echo "==> Cleaning previous dist artifacts"
rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR" "$STAGE_DIR"

echo "==> Staging RePadDesktop.app and Sunshine.app separately (for fast macdeployqt)"
ditto "$DESKTOP_APP_SRC" "$APP_OUT"
ditto "$SUNSHINE_APP_SRC" "$SUNSHINE_WORK"

if [ ! -f "$SUNSHINE_WORK/Contents/Resources/assets/apps.json" ] && [ -f "$SUNSHINE_APPS_JSON_SRC" ]; then
  mkdir -p "$SUNSHINE_WORK/Contents/Resources/assets"
  cp "$SUNSHINE_APPS_JSON_SRC" "$SUNSHINE_WORK/Contents/Resources/assets/apps.json"
fi

# Ensure Retina high-DPI rendering in Info.plist
/usr/libexec/PlistBuddy -c "Delete :NSHighResolutionCapable" "$APP_OUT/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :NSHighResolutionCapable bool true" "$APP_OUT/Contents/Info.plist"

echo "==> Running macdeployqt on RePadDesktop.app"
"$MACDEPLOYQT" "$APP_OUT" -always-overwrite || true

echo "==> Running macdeployqt on Sunshine.app"
"$MACDEPLOYQT" "$SUNSHINE_WORK" -always-overwrite || true

# Recursively fix own install IDs and bundle any remaining /opt/homebrew or /usr/local dylibs
fix_remaining_dylibs() {
  local bundle="$1"
  local fw_dir="$bundle/Contents/Frameworks"
  mkdir -p "$fw_dir"

  local changed=1
  local pass=0
  while [ "$changed" -eq 1 ] && [ "$pass" -lt 6 ]; do
    changed=0
    pass=$((pass + 1))

    while IFS= read -r -d '' bin; do
      if ! file -b "$bin" | grep -q "Mach-O"; then
        continue
      fi

      local self_id
      self_id="$(otool -D "$bin" | awk 'NR==2 {print $1}')"

      # Fix own LC_ID_DYLIB if it still points to /opt/homebrew or /usr/local
      if [[ "$self_id" == /opt/homebrew/* || "$self_id" == /usr/local/* ]]; then
        chmod u+w "$bin" 2>/dev/null || true
        if [[ "$bin" == *.framework/* ]]; then
          local fw_rel="${bin#*"/Contents/Frameworks/"}"
          install_name_tool -id "@rpath/$fw_rel" "$bin"
        else
          install_name_tool -id "@rpath/$(basename "$bin")" "$bin"
        fi
        self_id="$(otool -D "$bin" | awk 'NR==2 {print $1}')"
        changed=1
      fi

      # Fix actual linked dependencies (skip own install ID)
      while IFS= read -r dep; do
        [ -z "$dep" ] && continue
        if [ "$dep" = "$self_id" ]; then
          continue
        fi
        local base
        base="$(basename "$dep")"
        local target="$fw_dir/$base"
        if [[ "$dep" == *.framework/* ]]; then
          local fw_name
          fw_name="$(echo "$dep" | sed -E 's|.*/([^/]+\.framework)/.*|\1|')"
          local fw_rel
          fw_rel="$(echo "$dep" | sed -E 's|.*/([^/]+\.framework/.*)|\1|')"
          if [ ! -d "$fw_dir/$fw_name" ]; then
            local fw_src
            fw_src="$(echo "$dep" | sed -E 's|(.*/[^/]+\.framework)/.*|\1|')"
            ditto "$fw_src" "$fw_dir/$fw_name"
          fi
          chmod u+w "$bin" 2>/dev/null || true
          install_name_tool -change "$dep" "@rpath/$fw_rel" "$bin"
          changed=1
        else
          if [ ! -f "$target" ]; then
            cp -L "$dep" "$target"
            chmod 755 "$target"
            install_name_tool -id "@rpath/$base" "$target"
            changed=1
          fi
          chmod u+w "$bin" 2>/dev/null || true
          install_name_tool -change "$dep" "@rpath/$base" "$bin"
          changed=1
        fi
      done < <(otool -L "$bin" | awk 'NR>1 {print $1}' | grep -E '^(/opt/homebrew/|/usr/local/)' || true)
    done < <(find "$bundle/Contents" -type f -print0)
  done

  # Ensure the main executable has @executable_path/../Frameworks in LC_RPATH
  local main_exe
  main_exe="$(find "$bundle/Contents/MacOS" -maxdepth 1 -type f | head -n 1)"
  if [ -n "$main_exe" ]; then
    if ! otool -l "$main_exe" | grep -q "@executable_path/../Frameworks"; then
      install_name_tool -add_rpath "@executable_path/../Frameworks" "$main_exe"
    fi
  fi
}

echo "==> Fixing remaining Homebrew dylibs in RePadDesktop.app"
fix_remaining_dylibs "$APP_OUT"

echo "==> Fixing remaining Homebrew dylibs in Sunshine.app"
fix_remaining_dylibs "$SUNSHINE_WORK"

echo "==> Embedding Sunshine.app inside RePadDesktop.app/Contents/Resources/"
EMBEDDED_SUNSHINE="$APP_OUT/Contents/Resources/Sunshine.app"
mkdir -p "$APP_OUT/Contents/Resources"
mv "$SUNSHINE_WORK" "$EMBEDDED_SUNSHINE"

echo "==> Verifying ZERO external /opt/homebrew or /usr/local dependencies"
LEAKS=0
while IFS= read -r -d '' bin; do
  if ! file -b "$bin" | grep -q "Mach-O"; then
    continue
  fi
  BAD="$(otool -L "$bin" | awk 'NR>1 {print $1}' | grep -E '^(/opt/homebrew/|/usr/local/)' || true)"
  if [ -n "$BAD" ]; then
    echo "LEAK in $bin:" >&2
    echo "$BAD" >&2
    LEAKS=1
  fi
done < <(find "$APP_OUT/Contents" -type f -print0)

if [ "$LEAKS" -ne 0 ]; then
  echo "Error: Found unresolved Homebrew/local dylib references!" >&2
  exit 1
fi
echo "   OK: Zero external Homebrew/local dylib references across entire bundle."

echo "==> Ad-hoc code signing inside-out"
sign_bundle() {
  local bundle="$1"
  find "$bundle/Contents/Frameworks" "$bundle/Contents/PlugIns" -type f 2>/dev/null | while IFS= read -r f; do
    if file -b "$f" | grep -q "Mach-O"; then
      codesign --force --sign - "$f" >/dev/null 2>&1
    fi
  done
  find "$bundle/Contents/Frameworks" -maxdepth 1 -name "*.framework" 2>/dev/null | while IFS= read -r fw; do
    codesign --force --sign - "$fw" >/dev/null 2>&1
  done
  codesign --force --sign - "$bundle"
}

sign_bundle "$EMBEDDED_SUNSHINE"
sign_bundle "$APP_OUT"

echo "==> Verifying code signatures"
codesign --verify --deep --strict "$EMBEDDED_SUNSHINE"
codesign --verify --deep --strict "$APP_OUT"
echo "   OK: Code signatures valid."

echo "==> Staging DMG folder: $STAGE_DIR"
ditto "$APP_OUT" "$STAGE_DIR/RePadDesktop.app"
ln -s /Applications "$STAGE_DIR/Applications"

if [ "${SKIP_DMG:-0}" != "1" ]; then
  echo "==> Building DMG installer: $DMG_OUT"
  hdiutil create \
    -volname "RePad Desktop" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_OUT"

  rm -rf "$STAGE_DIR"

  echo ""
  echo "Packaging complete!"
  echo "  App: $APP_OUT"
  echo "  DMG: $DMG_OUT"
  du -sh "$APP_OUT" "$DMG_OUT"
else
  echo "App bundle ready at $APP_OUT (SKIP_DMG=1; staged at $STAGE_DIR)"
fi
