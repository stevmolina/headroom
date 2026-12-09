#!/usr/bin/env bash
# Shared by scripts/bundle.sh and scripts/release.sh. Source it, do not run it.

# Stops early, with the exact fix, when the Swift build cannot work.
# On the macOS 27 SDK, @State is a macro whose plugin (SwiftUIMacros) ships
# only in full Xcode.app, not in the Command Line Tools.
require_full_xcode() {
  local dev plugin
  dev="$(xcode-select -p 2>/dev/null || true)"
  plugin=""
  case "$dev" in
    ""|*CommandLineTools*) ;;
    *) plugin="$(find "$dev/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins" -name '*SwiftUIMacros*' 2>/dev/null | head -1 || true)" ;;
  esac
  if [ -z "$plugin" ]; then
    cat >&2 <<MSG
Headroom needs full Xcode to build from source (not just the Command Line Tools).
Active developer directory: ${dev:-none}
Fix:
  1. Install Xcode from the App Store, and open it once to accept the license.
  2. sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
Do not want Xcode? Install the ready-made app instead:
  curl -fsSL https://raw.githubusercontent.com/stevmolina/headroom/main/install.sh | bash
MSG
    exit 1
  fi
}

# assemble_app <app dir> <display name> <bundle id> <executable name> <binary> <version>
# Builds the .app folder (no signing).
assemble_app() {
  local app="$1" name="$2" id="$3" exec="$4" bin="$5" version="$6"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$bin" "$app/Contents/MacOS/$exec"
  cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns" 2>/dev/null || true
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${name}</string>
  <key>CFBundleDisplayName</key><string>${name}</string>
  <key>CFBundleIdentifier</key><string>${id}</string>
  <key>CFBundleExecutable</key><string>${exec}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version#v}</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
}
