#!/usr/bin/env bash
# Builds Headroom.app (release) and installs it to /Applications.
# Signs with your Apple Development identity when one is in the keychain;
# menu bar managers on macOS 27 (holzBar, Thaw) hide an ad-hoc app in
# ~/Applications even when it is set to stay visible.
#
# Only main replaces the installed app: install mode refuses unless the
# checkout is on main, matches origin/main, and is clean, so a stale
# checkout can never silently uninstall newer features.
# Usage: scripts/bundle.sh [--no-install] [--force-branch]
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="install"
FORCE=0
for arg in "$@"; do
  case "$arg" in
    --no-install) MODE="dev" ;;
    --force-branch) FORCE=1 ;;
    *) echo "bundle.sh: unknown flag: $arg (want --no-install or --force-branch)" >&2; exit 1 ;;
  esac
done

if [ "$MODE" = "install" ]; then
  git fetch origin 2>/dev/null || {
    echo "bundle.sh: refuse to install: cannot fetch origin; check the network, then retry." >&2
    exit 1
  }
  BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
  HEAD_SHA="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
  UPSTREAM_SHA="$(git rev-parse --short origin/main 2>/dev/null || echo unknown)"
  DIRTY_COUNT="$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$FORCE" -eq 1 ]; then
    if [ "$DIRTY_COUNT" -eq 0 ]; then STATE="clean"; else STATE="DIRTY ($DIRTY_COUNT file(s))"; fi
    echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
    echo "!! bundle.sh --force-branch: installing from branch '$BRANCH'"
    echo "!! commit $HEAD_SHA (upstream origin/main $UPSTREAM_SHA)"
    echo "!! working tree: $STATE"
    echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
  else
    FAIL=""
    [ "$BRANCH" = "main" ] || FAIL="${FAIL}not on main (on '$BRANCH'); "
    [ "$HEAD_SHA" = "$UPSTREAM_SHA" ] || FAIL="${FAIL}HEAD ($HEAD_SHA) does not match origin/main ($UPSTREAM_SHA); "
    [ "$DIRTY_COUNT" -eq 0 ] || FAIL="${FAIL}working tree is dirty ($DIRTY_COUNT file(s)); "
    if [ -n "$FAIL" ]; then
      echo "bundle.sh: refuse to install: ${FAIL}to test a branch run: scripts/bundle.sh --no-install" >&2
      exit 1
    fi
  fi
fi

if [ "$MODE" = "dev" ]; then
  APP="build/Headroom Dev.app"
  APP_NAME="Headroom Dev"
  BUNDLE_ID="dev.stevmolina.headroom.dev"
  EXEC="Headroom Dev"
else
  APP="build/Headroom.app"
  APP_NAME="Headroom"
  BUNDLE_ID="dev.stevmolina.headroom"
  EXEC="Headroom"
fi

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Headroom"
VERSION="0.1.$(git rev-list --count HEAD 2>/dev/null || echo 0)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXEC"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null || true
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleExecutable</key><string>${EXEC}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION#v}</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
IDENTITY="${HEADROOM_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  codesign --force --options runtime --sign "$IDENTITY" "$APP" >/dev/null
else
  codesign --force --sign - "$APP" >/dev/null
fi

if [ "$MODE" = "dev" ]; then
  echo "Built $APP (test copy, not installed). Run it with: open \"$APP\""
else
  # Exact match: this quits the installed app but never a "Headroom Dev" test copy.
  pkill -x Headroom 2>/dev/null || true
  rm -rf "/Applications/Headroom.app" "$HOME/Applications/Headroom.app"
  cp -R "$APP" "/Applications/Headroom.app"
  open "/Applications/Headroom.app"
  echo "Installed and opened /Applications/Headroom.app"
fi
